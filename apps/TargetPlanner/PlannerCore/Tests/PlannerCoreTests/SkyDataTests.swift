import CryptoKit
import Foundation
#if canImport(ImageIO)
import ImageIO
#endif
import Testing
@testable import PlannerCore

/// Packs, manifest, download and the JPEG codec (sky map Phase B). The sample pack holds two tiles of the
/// published base pack (tools/skymap/make_fixtures.py --pack).
@Suite struct TilePackTests {
    @Test func readsTheSamplePack() throws {
        let reader = try TilePackReader(url: Fixture.url("sky/pack-sample.sqlite"))
        #expect(reader.orders() == [0, 1, 2])
        #expect(reader.meta()["codec"] == "jpeg")
        let tile = try #require(reader.tile(order: 0, pixel: 4))
        #expect(tile.prefix(2) == Data([0xFF, 0xD8]))
        #expect(reader.tile(order: 2, pixel: 100) != nil)
        #expect(reader.tile(order: 1, pixel: 0) == nil)
    }

    #if canImport(ImageIO)
    /// ImageIO decodes a published tile to one 8-bit grey plane, 512 × 1536 (three lines stacked).
    @Test func imageIODecodesTheTile() throws {
        let reader = try TilePackReader(url: Fixture.url("sky/pack-sample.sqlite"))
        let data = try #require(reader.tile(order: 2, pixel: 100))
        let src = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(src, 0, nil))
        #expect(image.width == 512 && image.height == 1536)
        #expect(image.bitsPerPixel == 8 && image.bitsPerComponent == 8)
    }
    #endif

    @Test func manifestDecodes() throws {
        let m = try JSONDecoder().decode(PackManifest.self, from: Fixture.data("sky/manifest.json"))
        #expect(m.tag == "skytiles-nsns-dr0.2-v1" && SkyTileRelease.legacyTags.contains(m.tag))
        #expect(m.codec == "jpeg")
        #expect(m.curve == .nsns)
        #expect(m.orientation == .pack)
        #expect(m.firstDownloadToOrder == 4)
        let base = try #require(m.baseFile)
        #expect(base.name == "base.sqlite" && base.orders == [0, 1, 2] && base.firstDownload)
        #expect(m.coverageOrder3.count == 528)
        #expect(m.deepestOrder == 5)
        #expect(m.covers(TileKey(order: 2, pixel: 191)))
        let inside = TileKey(order: 5, pixel: m.coverageOrder3[10] << 4)
        #expect(m.covers(inside))
        let outside = (0..<Int64(768)).first { !m.coverageOrder3.contains($0) }!
        #expect(!m.covers(TileKey(order: 4, pixel: outside << 2)))
    }

    // MARK: Install

    final class PackFakeTransport: PackTransport, @unchecked Sendable {
        var files: [String: Data]
        /// Per name: how many of the next calls stop after this many bytes, as a dropped connection would.
        var cutAfter: [String: Int] = [:]
        /// Per name: the next calls serve corrupted bytes.
        var corruptCalls: [String: Int] = [:]
        private(set) var calls: [(name: String, offset: Int64)] = []
        private let lock = NSLock()

        init(files: [String: Data]) { self.files = files }

        func fetch(_ url: URL, appendingTo file: URL, from offset: Int64,
                   progress: @escaping @Sendable (Int64) -> Void) async throws {
            let name = url.lastPathComponent
            let (cut, corrupt) = lock.withLock { () -> (Int?, Bool) in
                calls.append((name, offset))
                let cut = cutAfter[name]
                cutAfter[name] = nil
                let corrupt = (corruptCalls[name] ?? 0) > 0
                if corrupt { corruptCalls[name]! -= 1 }
                return (cut, corrupt)
            }
            guard var data = files[name] else { throw PackError.missing(name) }
            if corrupt { data[data.count / 2] ^= 0xFF }
            var piece = data.subdata(in: Int(offset)..<data.count)
            if let cut { piece = piece.prefix(cut) }
            if !FileManager.default.fileExists(atPath: file.path) {
                FileManager.default.createFile(atPath: file.path, contents: nil)
            }
            let h = try FileHandle(forWritingTo: file)
            try h.seekToEnd()
            try h.write(contentsOf: piece)
            try h.close()
            progress(Int64(piece.count))
            if cut != nil { throw URLError(.networkConnectionLost) }
        }
    }

    private func entry(_ name: String, _ data: Data) -> PackManifest.File {
        let hex = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return PackManifest.File(name: name, bytes: Int64(data.count), sha256: hex, tiles: 1, orders: [0],
                                 regionOrder1Pixel: nil, firstDownload: true)
    }

    private func tempDir() -> URL {
        let d = FileManager.default.temporaryDirectory.appending(path: "packs-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    @Test func installsResumesAndChecks() async throws {
        let data = Data((0..<100_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        let file = entry("base.sqlite", data)
        let url = SkyTileRelease.url(file.name)
        let dir = tempDir()
        let t = PackFakeTransport(files: [file.name: data])

        // A dropped connection leaves a part file; the next install resumes from its end.
        t.cutAfter[file.name] = 40_000
        await #expect(throws: URLError.self) {
            try await PackStore.install(file, from: url, into: dir, transport: t)
        }
        #expect(PackStore.state(of: file, in: dir) == .partial(40_000))
        try await PackStore.install(file, from: url, into: dir, transport: t)
        #expect(t.calls.map(\.offset) == [0, 40_000])
        #expect(PackStore.state(of: file, in: dir) == .verified)
        #expect(try Data(contentsOf: dir.appending(path: file.name)) == data)

        // Verified files are not fetched again.
        try await PackStore.install(file, from: url, into: dir, transport: t)
        #expect(t.calls.count == 2)
    }

    @Test func badChecksumRetriesOnceThenFails() async throws {
        let data = Data(repeating: 7, count: 5_000) + Data(repeating: 9, count: 5_000)
        let file = entry("region-01.sqlite", data)
        let url = SkyTileRelease.url(file.name)

        let dir = tempDir()
        let t = PackFakeTransport(files: [file.name: data])
        t.corruptCalls[file.name] = 1
        try await PackStore.install(file, from: url, into: dir, transport: t)
        #expect(t.calls.map(\.offset) == [0, 0])
        #expect(PackStore.state(of: file, in: dir) == .verified)

        let dir2 = tempDir()
        let t2 = PackFakeTransport(files: [file.name: data])
        t2.corruptCalls[file.name] = 2
        await #expect(throws: PackError.checksum(file.name)) {
            try await PackStore.install(file, from: url, into: dir2, transport: t2)
        }
        #expect(PackStore.state(of: file, in: dir2) == .missing)
    }

    @Test func missingFileOnTheRelease() async throws {
        let file = entry("region-99.sqlite", Data([1, 2, 3]))
        let t = PackFakeTransport(files: [:])
        await #expect(throws: PackError.missing("region-99.sqlite")) {
            try await PackStore.install(file, from: SkyTileRelease.url(file.name), into: tempDir(), transport: t)
        }
    }

    @Test func releaseURL() {
        #expect(SkyTileRelease.url("manifest.json").absoluteString
                == "https://github.com/acuriouscosmos/Duo-apps/releases/download/skytiles-nsns-dr0.2-v2/manifest.json")
    }
}

/// The bundled star file (Resources/Sky/sky-stars.bin, read from the repo).
@Suite struct StarCatalogTests {
    private var url: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appending(path: "Resources/Sky/sky-stars.bin")
    }

    @Test func readsAndSorts() throws {
        let cat = try StarCatalog(data: Data(contentsOf: url))
        #expect(cat.stars.count == 83_479)
        #expect(cat.magnitudeLimit == 9)
        #expect(zip(cat.stars, cat.stars.dropFirst()).allSatisfy { $0.magnitude <= $1.magnitude })
        // Sirius first; Deneb is in the file where it should be.
        let sirius = cat.stars[0]
        #expect(abs(sirius.ra - 101.29) < 0.05 && abs(sirius.dec + 16.72) < 0.05)
        #expect(cat.stars.prefix(50).contains { abs($0.ra - 310.36) < 0.05 && abs($0.dec - 45.28) < 0.05 })
        #expect(cat.count(toMagnitude: 6) > 4_000 && cat.count(toMagnitude: 6) < 6_000)
        #expect(cat.count(toMagnitude: 9) == cat.stars.count)
        #expect(StarCatalog.limitingMagnitude(fieldDegrees: 180) < 6)
        #expect(StarCatalog.limitingMagnitude(fieldDegrees: 5) == 9)
    }
}
