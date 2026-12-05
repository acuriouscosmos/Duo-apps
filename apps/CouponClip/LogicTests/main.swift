// Logic tests for CouponClip, compiled with swiftc on the CI Mac (see build.yml "Logic tests").
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers
import Vision

var failures = 0
@MainActor func check(_ ok: Bool, _ name: String, _ detail: @autoclosure () -> String = "") {
    if ok { print("ok   \(name)") } else { failures += 1; print("FAIL \(name) \(detail())") }
}

var cal = Calendar(identifier: .gregorian)
cal.timeZone = .current
@MainActor func day(_ y: Int, _ m: Int, _ d: Int) -> Date { cal.date(from: DateComponents(year: y, month: m, day: d))! }
let now = day(2026, 12, 5)

// MARK: Parser

struct Case { let lines: [String]; let kind: CouponKind; let value: String; let expires: Date?; let store: String? }
let cases: [Case] = [
    Case(lines: ["CVS ExtraCare", "$3.00 OFF $15.00", "PURCHASE", "Expires 01/04/2027"],
         kind: .offPurchase, value: "$3 off $15", expires: day(2027, 1, 4), store: "CVS"),
    Case(lines: ["40% OFF", "ONE NON-SALE ITEM", "EXP 12/31/26"],
         kind: .percentOff, value: "40% off", expires: day(2026, 12, 31), store: nil),
    Case(lines: ["$2.00 OFF", "ANY NATURE MADE VITAMINS", "VALID 12/01/26 - 12/14/26"],
         kind: .offItem, value: "$2 off", expires: day(2026, 12, 14), store: nil),
    Case(lines: ["$5.00 EXTRABUCKS REWARDS", "EXPIRES DEC 31, 2026"],
         kind: .rewards, value: "$5 ExtraBucks", expires: day(2026, 12, 31), store: "CVS"),
    Case(lines: ["BUY 1 GET 1 FREE", "CVS HEALTH BRAND PAIN RELIEF"],
         kind: .freeItem, value: "BOGO", expires: nil, store: "CVS"),
    Case(lines: ["S4.00 OFF YOUR PURCHASE OF $20 OR MORE"],
         kind: .offPurchase, value: "$4 off $20", expires: nil, store: nil),
    Case(lines: ["$1 OFF", "BOUNTY PAPER TOWELS", "EXPIRES", "1/15/2027"],
         kind: .offItem, value: "$1 off", expires: day(2027, 1, 15), store: nil),
    Case(lines: ["20% OFF $50", "WALGREENS", "USE BY 12/20"],
         kind: .percentOff, value: "20% off $50+", expires: day(2026, 12, 20), store: "Walgreens"),
]
for (i, c) in cases.enumerated() {
    let p = CouponParser.parse(lines: c.lines, now: now, calendar: cal)
    check(p.kind == c.kind, "parse[\(i)] kind", "got \(p.kind)")
    check(p.value == c.value, "parse[\(i)] value", "got '\(p.value)'")
    check(p.expires == c.expires, "parse[\(i)] expires", "got \(String(describing: p.expires))")
    check(p.store == c.store, "parse[\(i)] store", "got \(String(describing: p.store))")
    check(p.looksLikeCoupon, "parse[\(i)] looks like coupon")
    print("     title: \(p.title)")
}
// Real CVS receipt (2026-12-05), lines as the scanner returned them.
let cvs: [(lines: [String], kind: CouponKind, value: String, expires: Date, title: String)] = [
    (["extrabucks", "$4.00", "rewards", "$4.00 ExtraBacks Rewards", "Expires 01/03/2027 (Up to $4.00)",
      "$4 ExtraBucks Rewards for purchasing 2", "Dove or MEN+Care Deodorant - excludes",
      "sprays, twin pks, whole body and holiday", "treats"],
     .rewards, "$4 ExtraBucks", day(2027, 1, 3),
     "$4 ExtraBucks Rewards for purchasing 2 Dove or MEN+Care Deodorant - excludes sprays, twin pks, whole body and holiday treats"),
    (["register for details.", "EXTRACARE CARD #: *1234 88316263578", "CPN#: 1083648", "CVS pharmacy", "40% off",
      "40% off one full-price item!", "Expires 12/11/2026 (Up to $99.00)", "7216 2635 9309 9003"],
     .percentOff, "40% off", day(2026, 12, 11), "40% off one full-price item!"),
    (["CVS pharmacy", "$3.00 off", "$3 off any NATURE'S BOUNTY Supplement", "Expires 12/11/2026 (Up to $3.00)",
      "7189 9168 9500 3007"],
     .offItem, "$3 off", day(2026, 12, 11), "$3 off any NATURE'S BOUNTY Supplement"),
]
for (i, c) in cvs.enumerated() {
    let p = CouponParser.parse(lines: c.lines, now: now, calendar: cal)
    check(p.kind == c.kind && p.value == c.value, "cvs[\(i)] kind/value", "got \(p.kind) '\(p.value)'")
    check(p.expires == c.expires, "cvs[\(i)] expires", "got \(String(describing: p.expires))")
    check(p.store == "CVS", "cvs[\(i)] store")
    check(p.title == c.title, "cvs[\(i)] title", "got '\(p.title)'")
}

let notCoupon = CouponParser.parse(lines: ["THANK YOU FOR SHOPPING", "RETURNS WITH RECEIPT"], now: now, calendar: cal)
check(!notCoupon.looksLikeCoupon, "non-coupon text is not a coupon")
check(CouponParser.parse(lines: ["$2.00 OFF", "ANY NATURE MADE VITAMINS"], now: now, calendar: cal).title
      == "$2.00 off Any Nature Made Vitamins", "title prettified")

// MARK: Encoders

check(BarcodeEncoder.code39Table.values.allSatisfy { $0.count == 9 && $0.filter { $0 == "1" }.count == 3 },
      "code39 table: 9 elements, 3 wide")
check(BarcodeEncoder.eanCheck([4, 0, 0, 6, 3, 8, 1, 3, 3, 3, 9, 3]) == 1, "EAN-13 check digit")
check(BarcodeEncoder.ean13("4006381333931")?.count == 95, "EAN-13 is 95 modules")
check(BarcodeEncoder.ean13("036000291452") == BarcodeEncoder.ean13("0036000291452"), "UPC-A maps to EAN-13")
check(BarcodeEncoder.ean8("9638507")?.count == 67, "EAN-8 adds check digit, 67 modules")
check(BarcodeEncoder.code39("lowercase ok") != nil && BarcodeEncoder.code39("BAD*") == nil, "code39 charset")

func padded(_ image: CGImage) -> CGImage {
    let pad = 80
    let w = image.width + 2 * pad, h = image.height + 2 * pad
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
    ctx.setFillColor(gray: 1, alpha: 1)
    ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
    ctx.draw(image, in: CGRect(x: pad, y: pad, width: image.width, height: image.height))
    return ctx.makeImage()!
}

func decode(_ image: CGImage) -> [String] {
    let request = VNDetectBarcodesRequest()
    try? VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
    return (request.results ?? []).compactMap(\.payloadStringValue)
}

let roundTrips: [(String, BarcodeFormat)] = [
    ("4006381333931", .ean13), ("96385074", .ean8), ("00012345678905", .itf),
    ("COUPON-42", .code39), ("9912345678901234567", .code128), ("410001234567890101234567000500", .code128), ("https://example.com/c/123", .qr),
    ("CPN 1234567890", .pdf417),
]
for (payload, format) in roundTrips {
    guard let img = BarcodeEncoder.cgImage(payload: payload, format: format, scale: 3) else {
        check(false, "render \(format)"); continue
    }
    let got = decode(padded(img))
    check(got.contains(payload), "Vision decodes redrawn \(format.title)", "got \(got)")
}
check(!BarcodeEncoder.canRender(payload: "123", format: .dataMatrix)
      && !BarcodeEncoder.canRender(payload: "123", format: .aztec), "unsupported formats fall back to the photo")
let titles = [
    CouponParser.parse(lines: ["S4.00 OFF YOUR PURCHASE OF $20 OR MORE"], now: now, calendar: cal).title,
    CouponParser.parse(lines: ["$1 OFF", "BOUNTY PAPER TOWELS", "EXPIRES", "1/15/2027"], now: now, calendar: cal).title,
    CouponParser.parse(lines: ["$5.00 EXTRABUCKS REWARDS"], now: now, calendar: cal).title,
]
check(titles == ["$4.00 off Your Purchase of $20 or More", "$1 off Bounty Paper Towels", "$5.00 ExtraBucks Rewards"],
      "titles cleaned", "\(titles)")

// MARK: Synthetic receipt through the whole analyzer

func receipt() -> Data {
    let w = 1100, h = 2600
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    ctx.setFillColor(CGColor(gray: 1, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
    let font = CTFontCreateWithName("Menlo" as CFString, 34, nil)
    var y = 90   // from the top
    func text(_ s: String) {
        let attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0, alpha: 1),
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: attrs))
        ctx.textPosition = CGPoint(x: 70, y: h - y)
        CTLineDraw(line, ctx)
        y += 56
    }
    func barcode(_ payload: String, printed: String? = nil) {
        let img = BarcodeEncoder.cgImage(payload: payload, format: .code128, scale: 3)!
        let bw = min(img.width, w - 140), bh = 150
        y += 10
        ctx.draw(img, in: CGRect(x: 70, y: h - y - bh, width: bw, height: bh))
        y += bh + 50
        text(printed ?? payload)
    }
    text("CVS pharmacy")
    text("STORE 1234  PROVIDENCE RI")
    text("ADVIL 24CT              9.99")
    text("TOTAL                   9.99")
    y += 30
    text("------------------------------")
    text("$3.00 OFF $15.00")
    text("YOUR PURCHASE")
    text("Expires 01/04/2027")
    barcode("9912345678901234567")
    y += 30
    text("------------------------------")
    text("40% OFF")
    text("ONE REGULAR PRICE ITEM")
    text("Expires 12/31/2026")
    barcode("420001234567890101234567009900", printed: "7216 2635 9309 9003")
    let out = NSMutableData()
    let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
    CGImageDestinationFinalize(dest)
    return out as Data
}

let receiptData = receipt()
if let img = ReceiptAnalyzer.loadImage(receiptData) {
    let (lines, codes) = ReceiptAnalyzer.recognize(img)
    print("     receipt image \(img.width)x\(img.height): \(lines.count) text rows, \(codes.count) barcodes")
    for l in lines { print("       text: \(l.text)") }
    let t = VNRecognizeTextRequest()
    do { try VNImageRequestHandler(cgImage: img, options: [:]).perform([t]) } catch { print("     text request error: \(error)") }
} else {
    check(false, "receipt image loads")
}
let drafts = await ReceiptAnalyzer.analyze(pages: [receiptData], now: now)
check(drafts.count == 2, "receipt: two coupons", "got \(drafts.count): \(drafts.map(\.barcode))")
if drafts.count == 2 {
    let (a, b) = (drafts[0], drafts[1])
    for d in drafts { print("     [\(d.store)] \(d.kind) '\(d.value)' '\(d.title)' exp \(String(describing: d.expires)) \(d.barcode)\n     text: \(d.details.replacingOccurrences(of: "\n", with: " | "))") }
    check(a.barcode == "9912345678901234567" && b.barcode == "420001234567890101234567009900", "receipt: barcodes in order")
    check(a.printedNumber.isEmpty && b.printedNumber.filter(\.isNumber) == "7216263593099003", "receipt: printed number kept when it differs",
          "a '\(a.printedNumber)' b '\(b.printedNumber)'")
    check(a.kind == .offPurchase && a.value == "$3 off $15", "receipt: first is $3 off $15", "\(a.kind) \(a.value)")
    check(b.kind == .percentOff && b.value == "40% off", "receipt: second is 40% off", "\(b.kind) \(b.value)")
    check(a.expires == day(2027, 1, 4) && b.expires == day(2026, 12, 31), "receipt: expiry dates")
    check(a.store == "CVS" && b.store == "CVS", "receipt: store CVS")
    check(!a.details.contains("ADVIL") && !b.details.contains("$3.00"), "receipt: segments don't bleed")
    check(a.include && b.include, "receipt: both pre-checked")
    check(a.barcodeImage != nil && a.scanImage != nil, "receipt: crops saved")
}

print(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")
exit(failures == 0 ? 0 : 1)
