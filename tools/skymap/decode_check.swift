// Sky map Phase A: can ImageIO decode each candidate tile codec, does it give the same 8-bit codes as the
// Python encoder's own decoder, and how long does one 512 x 1536 tile take? Run on the macOS runner:
//   xcrun swiftc -O decode_check.swift -o decode_check && ./decode_check <samples dir> <out.json>
// The samples dir holds samples.json (from tiles_probe.py) plus the encoded files and their expected .gray bytes.
import CoreGraphics
import Foundation
import ImageIO

struct Sample: Decodable { let file: String; let expect: String; let codec: String; let width: Int; let height: Int }
struct Result: Encodable {
    let file: String; let codec: String; let decoded: Bool; let format: String
    let max_diff: Int; let mean_abs_diff: Double; let median_ms: Double
}

func decode(_ data: Data) -> CGImage? {
    guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
    let opts = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
    return CGImageSourceCreateImageAtIndex(src, 0, opts)
}

/// The image's 8-bit grey values: raw bytes when it is already 8-bit grey, else drawn into a grey context.
func greyBytes(_ img: CGImage) -> ([UInt8], String) {
    let w = img.width, h = img.height
    let model = img.colorSpace?.model
    let fmt = "\(img.bitsPerComponent) bpc, \(img.bitsPerPixel) bpp, \(model == .monochrome ? "grey" : "colour")"
    if img.bitsPerComponent == 8, img.bitsPerPixel == 8, model == .monochrome,
       let cf = img.dataProvider?.data, let p = CFDataGetBytePtr(cf) {
        var out = [UInt8](repeating: 0, count: w * h)
        for y in 0..<h { for x in 0..<w { out[y * w + x] = p[y * img.bytesPerRow + x] } }
        return (out, fmt + ", raw")
    }
    var out = [UInt8](repeating: 0, count: w * h)
    let space = model == .monochrome ? img.colorSpace! : CGColorSpaceCreateDeviceGray()
    out.withUnsafeMutableBytes { buf in
        let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                            space: space, bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
    }
    return (out, fmt + ", drawn")
}

let args = CommandLine.arguments
let dir = URL(fileURLWithPath: args[1])
let samples = try JSONDecoder().decode([Sample].self, from: Data(contentsOf: dir.appending(path: "samples.json")))
var results: [Result] = []
for s in samples {
    let data = try Data(contentsOf: dir.appending(path: s.file))
    let expect = [UInt8](try Data(contentsOf: dir.appending(path: s.expect)))
    guard let img = decode(data), img.width == s.width, img.height == s.height else {
        results.append(Result(file: s.file, codec: s.codec, decoded: false, format: "ImageIO returned no image",
                              max_diff: 999, mean_abs_diff: 999, median_ms: .nan))
        print("\(s.file): NOT DECODED")
        continue
    }
    let (grey, fmt) = greyBytes(img)
    var maxDiff = 0, sum = 0
    for i in 0..<min(grey.count, expect.count) {
        let d = abs(Int(grey[i]) - Int(expect[i])); maxDiff = max(maxDiff, d); sum += d
    }
    var times: [Double] = []
    for _ in 0..<15 {
        let t0 = DispatchTime.now().uptimeNanoseconds
        _ = decode(data).map { greyBytes($0) }
        times.append(Double(DispatchTime.now().uptimeNanoseconds - t0) / 1e6)
    }
    times.sort()
    let r = Result(file: s.file, codec: s.codec, decoded: true, format: fmt, max_diff: maxDiff,
                   mean_abs_diff: Double(sum) / Double(max(1, expect.count)), median_ms: times[times.count / 2])
    results.append(r)
    print("\(s.file): \(fmt), max diff \(maxDiff), \(String(format: "%.2f", r.median_ms)) ms")
}
let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
try enc.encode(["results": results]).write(to: URL(fileURLWithPath: args[2]))
