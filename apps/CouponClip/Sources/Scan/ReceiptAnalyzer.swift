import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision

/// Finds the coupons on receipt photos.
///
/// Each decoded barcode is one coupon. Its text is the block of lines above it (up to the
/// previous coupon, a dashed separator or a large gap) plus the printed number / expiry just
/// below it. Pages with no decodable barcode fall back to long printed digit strings.
/// No UIKit, so it also runs in the CI logic tests.
nonisolated enum ReceiptAnalyzer {

    nonisolated struct TextLine: Sendable {
        var text: String
        /// Normalized, top-left origin.
        var rect: CGRect
    }

    nonisolated struct Code: Sendable {
        var payload: String
        var format: BarcodeFormat
        var rect: CGRect
        var fromText: Bool
    }

    @concurrent
    static func analyze(pages: [Data], now: Date = .now) async -> [CouponDraft] {
        var drafts: [CouponDraft] = []
        var receiptStore: String?
        for (index, data) in pages.enumerated() {
            guard let image = loadImage(data) else { continue }
            let (lines, codes) = recognize(image)
            let pageText = lines.map(\.text).joined(separator: "\n")
            if receiptStore == nil {
                receiptStore = CouponParser.detectStore(in: pageText)
                    ?? (index == 0 ? headerName(lines) : nil)
            }
            drafts += coupons(lines: lines, codes: codes, image: image, now: now)
        }
        for i in drafts.indices where drafts[i].store.isEmpty {
            drafts[i].store = receiptStore ?? ""
        }
        return dedupe(drafts)
    }

    // MARK: Vision

    static func recognize(_ image: CGImage) -> ([TextLine], [Code]) {
        let textRequest = VNRecognizeTextRequest()
        textRequest.recognitionLevel = .accurate
        textRequest.usesLanguageCorrection = true
        let barcodeRequest = VNDetectBarcodesRequest()
        // Separate calls: if one request fails (e.g. no text model), the other still runs.
        try? VNImageRequestHandler(cgImage: image, options: [:]).perform([barcodeRequest])
        do {
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([textRequest])
        } catch {
            textRequest.usesLanguageCorrection = false
            textRequest.recognitionLevel = .fast
            try? VNImageRequestHandler(cgImage: image, options: [:]).perform([textRequest])
        }
        let raw: [TextLine] = (textRequest.results ?? []).compactMap { obs in
            guard let s = obs.topCandidates(1).first?.string.trimmingCharacters(in: .whitespaces),
                  !s.isEmpty else { return nil }
            return TextLine(text: s, rect: flip(obs.boundingBox))
        }
        var codes: [Code] = []
        for obs in barcodeRequest.results ?? [] {
            guard let payload = obs.payloadStringValue, !payload.isEmpty else { continue }
            let rect = flip(obs.boundingBox)
            if codes.contains(where: { $0.payload == payload && $0.rect.insetBy(dx: -0.02, dy: -0.02).intersects(rect) }) {
                continue
            }
            codes.append(Code(payload: payload, format: format(for: obs.symbology), rect: rect, fromText: false))
        }
        return (mergeRows(raw), codes.sorted { $0.rect.minY < $1.rect.minY })
    }

    static func format(for symbology: VNBarcodeSymbology) -> BarcodeFormat {
        switch symbology {
        case .code128: .code128
        case .ean13: .ean13
        case .ean8: .ean8
        case .upce: .upcE
        case .i2of5, .i2of5Checksum, .itf14: .itf
        case .code39, .code39Checksum, .code39FullASCII, .code39FullASCIIChecksum: .code39
        case .pdf417: .pdf417
        case .qr: .qr
        case .aztec: .aztec
        case .dataMatrix: .dataMatrix
        default: .other
        }
    }

    /// Vision is bottom-left origin; everything here is top-left.
    static func flip(_ r: CGRect) -> CGRect {
        CGRect(x: r.minX, y: 1 - r.maxY, width: r.width, height: r.height)
    }

    /// Joins observations on the same printed row ("ADVIL 24CT" … "9.99").
    static func mergeRows(_ items: [TextLine]) -> [TextLine] {
        var rows: [[TextLine]] = []
        for item in items.sorted(by: { $0.rect.midY < $1.rect.midY }) {
            if let row = rows.last, let first = row.first,
               abs(item.rect.midY - first.rect.midY) < 0.5 * min(item.rect.height, first.rect.height) {
                rows[rows.count - 1].append(item)
            } else {
                rows.append([item])
            }
        }
        return rows.map { row in
            let sorted = row.sorted { $0.rect.minX < $1.rect.minX }
            let rect = sorted.dropFirst().reduce(sorted[0].rect) { $0.union($1.rect) }
            return TextLine(text: sorted.map(\.text).joined(separator: " "), rect: rect)
        }
    }

    // MARK: Segmentation

    static func coupons(lines: [TextLine], codes found: [Code], image: CGImage, now: Date) -> [CouponDraft] {
        var lines = lines
        var codes = found
        if codes.isEmpty {
            // No decodable barcode: use printed digit strings (10–30 digits) as the numbers.
            var keep: [TextLine] = []
            for line in lines {
                let digits = line.text.filter { $0.isASCII && $0.isNumber }
                if CouponParser.isMostlyDigits(line.text), (10...30).contains(digits.count) {
                    codes.append(Code(payload: digits, format: .code128, rect: line.rect, fromText: true))
                } else {
                    keep.append(line)
                }
            }
            lines = keep
        }
        guard !codes.isEmpty else { return [] }

        let heights = lines.map(\.rect.height).sorted()
        let lineHeight = heights.isEmpty ? 0.01 : max(heights[heights.count / 2], 0.003)
        var used = Set<Int>()
        var upperBound: CGFloat = 0
        var drafts: [CouponDraft] = []

        for (ci, code) in codes.enumerated() {
            // Lines above the barcode, walking upward.
            var block: [Int] = []
            var lastTop = code.rect.minY
            for i in lines.indices.reversed() where !used.contains(i) {
                let line = lines[i]
                guard line.rect.midY < code.rect.minY + lineHeight * 0.3 else { continue }
                guard line.rect.midY > upperBound else { break }
                let gap = lastTop - line.rect.maxY
                if gap > lineHeight * (block.isEmpty ? 6 : 3.5) { break }
                if CouponParser.isSeparator(line.text) { break }
                block.append(i)
                lastTop = line.rect.minY
                if block.count >= 12 { break }
            }
            // Printed number / expiry just below (or beside) the barcode.
            let nextTop = ci + 1 < codes.count ? codes[ci + 1].rect.minY : 1
            var below: [Int] = []
            for i in lines.indices where !used.contains(i) && !block.contains(i) {
                let line = lines[i]
                guard line.rect.midY >= code.rect.minY + lineHeight * 0.3,
                      line.rect.minY < min(code.rect.maxY + lineHeight * 3, nextTop) else { continue }
                let isExpiry = CouponParser.firstMatch(CouponParser.expiryKeyword, in: line.text.uppercased()) != nil
                if CouponParser.isMostlyDigits(line.text) || isExpiry || line.rect.midY < code.rect.maxY {
                    below.append(i)
                }
            }
            used.formUnion(block)
            used.formUnion(below)
            upperBound = max(code.rect.maxY, below.map { lines[$0].rect.maxY }.max() ?? 0)

            let segment = (block + below).map { lines[$0] }.sorted { $0.rect.midY < $1.rect.midY }
            drafts.append(makeDraft(code: code, segment: segment, image: image, now: now))
        }
        return drafts
    }

    static func makeDraft(code: Code, segment: [TextLine], image: CGImage, now: Date) -> CouponDraft {
        let texts = segment.map(\.text)
        let parsed = CouponParser.parse(lines: texts, now: now)
        var d = CouponDraft()
        d.store = parsed.store ?? ""
        d.kind = parsed.kind
        d.title = parsed.title.isEmpty ? "Coupon" : parsed.title
        d.value = parsed.value
        d.details = texts.joined(separator: "\n")
        d.barcode = code.payload
        d.format = code.format
        d.expires = parsed.expires
        d.barcodeFromText = code.fromText
        if !code.fromText {
            // First mostly-digit line at or below the barcode whose digits differ from the payload.
            let payloadDigits = code.payload.filter { $0.isASCII && $0.isNumber }
            for line in segment where line.rect.midY > code.rect.minY && CouponParser.isMostlyDigits(line.text) {
                let digits = line.text.filter { $0.isASCII && $0.isNumber }
                if digits != payloadDigits && digits != code.payload {
                    d.printedNumber = line.text.trimmingCharacters(in: .whitespaces)
                }
                break
            }
        }
        d.include = parsed.looksLikeCoupon
        let region = segment.reduce(code.rect) { $0.union($1.rect) }
        if let crop = crop(image, region.insetBy(dx: -0.03, dy: -0.01)) {
            d.scanImage = encode(downscale(crop, maxSide: 1600), type: .jpeg)
        }
        if !code.fromText {
            var r = code.rect
            r = r.insetBy(dx: -r.width * 0.08, dy: -max(r.height * 0.15, r.width * 0.04))
            if let crop = crop(image, r) { d.barcodeImage = encode(crop, type: .png) }
        }
        return d
    }

    /// Same barcode photographed twice (overlapping photos): keep the copy with more text.
    static func dedupe(_ drafts: [CouponDraft]) -> [CouponDraft] {
        var out: [CouponDraft] = []
        for d in drafts {
            if let i = out.firstIndex(where: { $0.barcode == d.barcode }) {
                if d.details.count > out[i].details.count { out[i] = d }
            } else {
                out.append(d)
            }
        }
        return out
    }

    /// First line with real words on the first page — usually the store name.
    static func headerName(_ lines: [TextLine]) -> String? {
        for line in lines.prefix(4) {
            let letters = line.text.filter(\.isLetter)
            if letters.count >= 3 && letters.count * 2 >= line.text.count {
                return CouponParser.prettify(line.text)
            }
        }
        return nil
    }

    // MARK: Images

    static func loadImage(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,   // apply EXIF orientation
            kCGImageSourceThumbnailMaxPixelSize: 4096,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    static func crop(_ image: CGImage, _ normalized: CGRect) -> CGImage? {
        let w = CGFloat(image.width), h = CGFloat(image.height)
        let r = CGRect(x: normalized.minX * w, y: normalized.minY * h,
                       width: normalized.width * w, height: normalized.height * h)
            .integral
            .intersection(CGRect(x: 0, y: 0, width: w, height: h))
        guard !r.isNull, r.width >= 4, r.height >= 4 else { return nil }
        return image.cropping(to: r)
    }

    static func downscale(_ image: CGImage, maxSide: Int) -> CGImage {
        let side = max(image.width, image.height)
        guard side > maxSide else { return image }
        let scale = CGFloat(maxSide) / CGFloat(side)
        let w = Int(CGFloat(image.width) * scale), h = Int(CGFloat(image.height) * scale)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return image }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage() ?? image
    }

    static func encode(_ image: CGImage, type: UTType, quality: Double = 0.8) -> Data? {
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, type.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return out as Data
    }
}
