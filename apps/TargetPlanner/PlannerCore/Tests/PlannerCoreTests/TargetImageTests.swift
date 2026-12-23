import Foundation
import Testing
@testable import PlannerCore
#if canImport(ImageIO)
import ImageIO
#endif

/// Real-sky pictures of targets. The fixture is a release of three targets written by
/// tools/skymap/target_images.py (`write_release`): LDN 1622 and M42 in line colours, M31 as a photo.
@Suite struct TargetImageTests {
    private func manifest() throws -> TargetImageManifest {
        try JSONDecoder().decode(TargetImageManifest.self, from: Fixture.data("target-images/manifest.json"))
    }

    private func reader() throws -> TargetImageReader {
        try TargetImageReader(url: Fixture.url("target-images/thumbs.sqlite"))
    }

    @Test func manifestNamesTheThumbnails() throws {
        var m = try manifest()
        #expect(m.tag == TargetImageRelease.tag && m.targets == 3)
        let f = try #require(m.thumbs)
        #expect(f.name == "thumbs.sqlite")
        #expect(try f.sha256 == PackStore.sha256(of: Fixture.url("target-images/thumbs.sqlite")))
        // A later format is not read as this one.
        m.formatVersion = 2
        #expect(m.thumbs == nil)
        #expect(TargetImageRelease.url("banners.bin").absoluteString
                == "https://github.com/acuriouscosmos/Duo-apps/releases/download/targetimages-v1/banners.bin")
    }

    @Test func readsByID() throws {
        let r = try reader()
        #expect(r.entry("M31")?.source == .photo)
        #expect(r.entry("M42")?.source == .lines)
        #expect(r.entry("LDN1622")?.source == .lines)
        // WebP: "RIFF....WEBP".
        let data = try #require(r.entry("M31")?.thumbnail)
        #expect(data.prefix(4) == Data("RIFF".utf8) && data.dropFirst(8).prefix(4) == Data("WEBP".utf8))
        // No picture is no entry, and the reader goes on.
        #expect(r.entry("NGC0") == nil && r.entry("") == nil && r.entry("M31' OR 1=1") == nil)
        #expect(r.entry("M42") != nil)
        #expect(throws: PackError.self) { try TargetImageReader(url: Fixture.url("target-images/manifest.json")) }
        #expect(throws: PackError.self) { try TargetImageReader(url: Fixture.url("target-images/none.sqlite")) }
    }

    @Test func bannersReadBackFromTheirRange() throws {
        let r = try reader(), file = try Fixture.data("target-images/banners.bin")
        var names = Set<String>(), end: Int64 = 0
        for id in ["LDN1622", "M31", "M42"] {
            let b = try #require(r.entry(id)?.banner)
            #expect(b.offset == end)
            end = b.offset + Int64(b.length)
            let data = file.subdata(in: Int(b.offset)..<Int(end))
            #expect(b.matches(data))
            #expect(b.rangeHeader == "bytes=\(b.offset)-\(end - 1)")
            // Short, shifted or changed bytes are refused.
            #expect(!b.matches(data.dropLast()) && !b.matches(Data()))
            var bad = data
            bad[bad.startIndex + 100] ^= 1
            #expect(!b.matches(bad))
            names.insert(b.cacheName)
        }
        #expect(end == Int64(file.count) && names.count == 3)
        // Only a partial answer: a 200 is the whole file.
        #expect(TargetBanner.accepts(status: 206) && !TargetBanner.accepts(status: 200) && !TargetBanner.accepts(status: 404))
    }

    #if canImport(ImageIO)
    /// The plan's limit: under 5 ms to decode one thumbnail, else the pack would have to be JPEG.
    @Test func thumbnailDecodesQuickly() throws {
        let data = try #require(reader().entry("M42")?.thumbnail)
        var times: [Duration] = []
        for _ in 0..<40 {
            times.append(try ContinuousClock().measure {
                let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
                let options = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
                let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, options))
                #expect(image.width == 192 && image.height == 192)
            })
        }
        let median = times.sorted()[20]
        print("Target thumbnail decode: \(median)")
        #expect(median < .milliseconds(5))
    }
    #endif
}
