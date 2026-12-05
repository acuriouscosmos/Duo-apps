import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation

/// Redraws a barcode from its number. EAN-13/UPC-A, EAN-8, ITF and Code 39 are encoded here;
/// Code 128, PDF417, QR and Aztec use Core Image. Anything else returns nil and the app shows
/// the barcode cropped from the photo instead. No UIKit, so the CI logic tests can decode the
/// output with Vision.
nonisolated enum BarcodeEncoder {

    static func cgImage(payload: String, format: BarcodeFormat, scale: Int = 4) -> CGImage? {
        let p = payload.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !p.isEmpty else { return nil }
        if let modules = modules(for: p, format: format) {
            return image(modules: modules, scale: scale)
        }
        if let ci = ciImage(payload: p, format: format) {
            return render(ci, scale: scale, oneDimensional: !format.isTwoDimensional)
        }
        return nil
    }

    static func canRender(payload: String, format: BarcodeFormat) -> Bool {
        cgImage(payload: payload, format: format, scale: 1) != nil
    }

    // MARK: 1-D encoders (true = bar)

    static func modules(for payload: String, format: BarcodeFormat) -> [Bool]? {
        switch format {
        case .ean13: ean13(payload)
        case .ean8: ean8(payload)
        case .itf: itf(payload)
        case .code39: code39(payload)
        default: nil
        }
    }

    static let eanL = ["0001101", "0011001", "0010011", "0111101", "0100011",
                       "0110001", "0101111", "0111011", "0110111", "0001011"]
    static let eanR = ["1110010", "1100110", "1101100", "1000010", "1011100",
                       "1001110", "1010000", "1000100", "1001000", "1110100"]
    static let eanG = eanR.map { String($0.reversed()) }
    static let eanParity = ["LLLLLL", "LLGLGG", "LLGGLG", "LLGGGL", "LGLLGG",
                            "LGGLLG", "LGGGLL", "LGLGLG", "LGLGGL", "LGGLGL"]

    static func digits(_ s: String) -> [Int]? {
        guard !s.isEmpty, s.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return s.compactMap(\.wholeNumberValue)
    }

    /// GS1 check digit: weights 3,1,3,… from the right.
    static func eanCheck(_ d: [Int]) -> Int {
        var sum = 0
        for (i, v) in d.reversed().enumerated() { sum += v * (i % 2 == 0 ? 3 : 1) }
        return (10 - sum % 10) % 10
    }

    static func bits(_ s: String) -> [Bool] { s.map { $0 == "1" } }

    static func ean13(_ s: String) -> [Bool]? {
        guard var d = digits(s) else { return nil }
        switch d.count {
        case 12:
            // UPC-A with its check digit → EAN-13 with a leading 0; otherwise add the check digit.
            if eanCheck(Array(d[0..<11])) == d[11] { d.insert(0, at: 0) } else { d.append(eanCheck(d)) }
        case 11:
            d.append(eanCheck(d)); d.insert(0, at: 0)
        case 13:
            break
        default:
            return nil
        }
        let parity = Array(eanParity[d[0]])
        var out = bits("101")
        for i in 1...6 { out += bits(parity[i - 1] == "L" ? eanL[d[i]] : eanG[d[i]]) }
        out += bits("01010")
        for i in 7...12 { out += bits(eanR[d[i]]) }
        out += bits("101")
        return out
    }

    static func ean8(_ s: String) -> [Bool]? {
        guard var d = digits(s) else { return nil }
        if d.count == 7 { d.append(eanCheck(d)) }
        guard d.count == 8 else { return nil }
        var out = bits("101")
        for i in 0..<4 { out += bits(eanL[d[i]]) }
        out += bits("01010")
        for i in 4..<8 { out += bits(eanR[d[i]]) }
        out += bits("101")
        return out
    }

    static let itfPatterns = ["00110", "10001", "01001", "11000", "00101",
                              "10100", "01100", "00011", "10010", "01010"]

    static func itf(_ s: String) -> [Bool]? {
        guard var d = digits(s), d.count >= 2 else { return nil }
        if d.count % 2 == 1 { d.insert(0, at: 0) }
        var out: [Bool] = []
        func add(_ bar: Bool, wide: Bool) { out += Array(repeating: bar, count: wide ? 3 : 1) }
        for bar in [true, false, true, false] { add(bar, wide: false) }   // start
        for i in stride(from: 0, to: d.count, by: 2) {
            let a = Array(itfPatterns[d[i]]), b = Array(itfPatterns[d[i + 1]])
            for k in 0..<5 {
                add(true, wide: a[k] == "1")
                add(false, wide: b[k] == "1")
            }
        }
        add(true, wide: true); add(false, wide: false); add(true, wide: false)   // stop
        return out
    }

    /// Code 39: 9 elements per character (bar, space, …), 1 = wide.
    static let code39Table: [Character: String] = [
        "0": "000110100", "1": "100100001", "2": "001100001", "3": "101100000", "4": "000110001",
        "5": "100110000", "6": "001110000", "7": "000100101", "8": "100100100", "9": "001100100",
        "A": "100001001", "B": "001001001", "C": "101001000", "D": "000011001", "E": "100011000",
        "F": "001011000", "G": "000001101", "H": "100001100", "I": "001001100", "J": "000011100",
        "K": "100000011", "L": "001000011", "M": "101000010", "N": "000010011", "O": "100010010",
        "P": "001010010", "Q": "000000111", "R": "100000110", "S": "001000110", "T": "000010110",
        "U": "110000001", "V": "011000001", "W": "111000000", "X": "010010001", "Y": "110010000",
        "Z": "011010000", "-": "010000101", ".": "110000100", " ": "011000100", "$": "010101000",
        "/": "010100010", "+": "010001010", "%": "000101010", "*": "010010100",
    ]

    static func code39(_ s: String) -> [Bool]? {
        let body = s.uppercased()
        guard !body.isEmpty, !body.contains("*"), body.allSatisfy({ code39Table[$0] != nil }) else { return nil }
        let chars = Array("*" + body + "*")
        var out: [Bool] = []
        for (ci, ch) in chars.enumerated() {
            let pattern = Array(code39Table[ch]!)
            for k in 0..<9 {
                out += Array(repeating: k % 2 == 0, count: pattern[k] == "1" ? 3 : 1)
            }
            if ci < chars.count - 1 { out.append(false) }   // inter-character gap
        }
        return out
    }

    static func image(modules: [Bool], scale: Int, quiet: Int = 10, heightRatio: Double = 0.35) -> CGImage? {
        let s = max(1, scale)
        let width = (modules.count + 2 * quiet) * s
        let height = max(Int(Double(width) * heightRatio), 20)
        guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceGray(),
                                  bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setFillColor(gray: 0, alpha: 1)
        for (i, bar) in modules.enumerated() where bar {
            ctx.fill(CGRect(x: (quiet + i) * s, y: 0, width: s, height: height))
        }
        return ctx.makeImage()
    }

    // MARK: Core Image

    static func ciImage(payload: String, format: BarcodeFormat) -> CIImage? {
        switch format {
        case .code128:
            // Plain ASCII only: GS1-128 (FNC1 / control characters) can't be rebuilt reliably.
            guard payload.unicodeScalars.allSatisfy({ $0.value >= 32 && $0.value < 127 }),
                  let data = payload.data(using: .ascii) else { return nil }
            let f = CIFilter.code128BarcodeGenerator()
            f.message = data
            f.quietSpace = 10
            return f.outputImage
        case .qr:
            guard let data = payload.data(using: .utf8) else { return nil }
            let f = CIFilter.qrCodeGenerator()
            f.message = data
            f.correctionLevel = "M"
            return f.outputImage
        case .aztec:
            guard let data = payload.data(using: .utf8) else { return nil }
            let f = CIFilter.aztecCodeGenerator()
            f.message = data
            return f.outputImage
        case .pdf417:
            guard let data = payload.data(using: .utf8) else { return nil }
            let f = CIFilter.pdf417BarcodeGenerator()
            f.message = data
            return f.outputImage
        default:
            return nil
        }
    }

    static func render(_ image: CIImage, scale: Int, oneDimensional: Bool) -> CGImage? {
        let extent = image.extent
        guard extent.width > 0, extent.height > 0, extent.width.isFinite else { return nil }
        let sx = CGFloat(max(1, scale))
        // 1-D codes: make the bars tall enough to scan comfortably.
        let sy = oneDimensional ? max(sx, (extent.width * sx * 0.35 / extent.height).rounded()) : sx
        let scaled = image.samplingNearest().transformed(by: CGAffineTransform(scaleX: sx, y: sy))
        return CIContext(options: [.useSoftwareRenderer: false]).createCGImage(scaled, from: scaled.extent)
    }
}
