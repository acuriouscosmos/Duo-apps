import CryptoKit
import Foundation
import Testing
@testable import PlannerCore

/// A canned server for PackStream: replies by file name, honours Range when told to, can drop the connection
/// part way or never finish.
final class PackStubProtocol: URLProtocol, @unchecked Sendable {
    struct Reply {
        var body = Data()
        /// Answer a Range request with 206 and the tail (a server without range support sends 200 and everything).
        var honoursRange = true
        var status: Int?
        /// Send this many bytes of the answer, then fail as a dropped connection.
        var dropAfter: Int?
        /// The file the download is written to. A real connection drops after its bytes were delivered; the stub
        /// waits (up to 5 seconds) until this file holds them, because a failure reported in the same breath as the
        /// data lets URLSession on Apple platforms discard data it has not delivered yet (seen in CI run 234).
        var dropOnceWritten: URL?
        /// Send the answer and never finish (for cancellation).
        var stalls = false
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var replies: [String: Reply] = [:]
    nonisolated(unsafe) private static var seenRanges: [String: [String?]] = [:]

    static func set(_ name: String, _ reply: Reply) {
        lock.withLock { replies[name] = reply }
    }

    static func ranges(_ name: String) -> [String?] {
        lock.withLock { seenRanges[name] ?? [] }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url else { return }
        let name = url.lastPathComponent
        let range = request.value(forHTTPHeaderField: "Range")
        let reply = Self.lock.withLock { () -> Reply? in
            Self.seenRanges[name, default: []].append(range)
            return Self.replies[name]
        }
        guard let reply else {
            respond(url, 404)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        var status = reply.status ?? 200
        var body = reply.body
        if reply.status == nil, reply.honoursRange, let range, range.hasPrefix("bytes="),
           let from = Int(range.dropFirst(6).dropLast()), from <= body.count {
            status = 206
            body = body.subdata(in: from..<body.count)
        }
        respond(url, status)
        let send = reply.dropAfter.map { body.prefix($0) } ?? body
        // Pieces of 30,000 bytes, as a network would deliver them.
        var at = send.startIndex
        while at < send.endIndex {
            let end = min(at + 30_000, send.endIndex)
            client?.urlProtocol(self, didLoad: Data(send[at..<end]))
            at = end
        }
        if let dropAfter = reply.dropAfter {
            let written = reply.dropOnceWritten
            DispatchQueue.global().async { [self] in
                if let written {
                    for _ in 0..<250 {
                        let size = (try? FileManager.default.attributesOfItem(atPath: written.path)[.size] as? Int) ?? 0
                        if size >= dropAfter { break }
                        Thread.sleep(forTimeInterval: 0.02)
                    }
                }
                client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
            }
        } else if !reply.stalls {
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    private func respond(_ url: URL, _ status: Int) {
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    }
}

/// The app's transport in miniature: PackStore.install over a PackStream.
struct StreamTransport: PackTransport {
    let stream: PackStream

    func fetch(_ url: URL, appendingTo file: URL, from offset: Int64,
               progress: @escaping @Sendable (Int64) -> Void) async throws {
        try await stream.fetch(URLRequest(url: url), appendingTo: file, from: offset, progress: progress)
    }
}

@Suite struct PackStreamTests {
    final class Progress: @unchecked Sendable {
        private let lock = NSLock()
        private var seen: [Int64] = []
        func add(_ n: Int64) { lock.withLock { seen.append(n) } }
        var values: [Int64] { lock.withLock { seen } }
    }

    private func stream() -> PackStream {
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [PackStubProtocol.self]
        return PackStream(configuration: c)
    }

    private func tempDir() -> URL {
        let d = FileManager.default.temporaryDirectory.appending(path: "stream-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    /// A name no other test uses, so tests can run side by side against the shared stub.
    private func unique(_ stem: String) -> String { "\(stem)-\(UUID().uuidString).sqlite" }

    private func url(_ name: String) -> URL { URL(string: "https://packs.test/release/\(name)")! }

    private func bytes(_ count: Int, seed: Int = 31) -> Data {
        Data((0..<count).map { UInt8(truncatingIfNeeded: $0 &* seed &+ ($0 >> 8)) })
    }

    private func entry(_ name: String, _ data: Data) -> PackManifest.File {
        let hex = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return PackManifest.File(name: name, bytes: Int64(data.count), sha256: hex, tiles: 1, orders: [0],
                                 regionOrder1Pixel: nil, firstDownload: true)
    }

    @Test func aWholeFileArrivesInPieces() async throws {
        let s = stream()
        defer { s.invalidate() }
        let name = unique("whole")
        let data = bytes(200_000)
        PackStubProtocol.set(name, .init(body: data))
        let part = tempDir().appending(path: name + ".part")
        let progress = Progress()
        try await s.fetch(URLRequest(url: url(name)), appendingTo: part, from: 0) { progress.add($0) }
        #expect(try Data(contentsOf: part) == data)
        #expect(PackStubProtocol.ranges(name) == [nil])
        let seen = progress.values
        #expect(seen.last == Int64(data.count))
        #expect(seen == seen.sorted())
        // Reported in steps, not once per byte or per piece smaller than the step.
        #expect(seen.count >= 2 && seen.count <= 5)
    }

    @Test func aResumeAsksForTheRestAndAppends() async throws {
        let s = stream()
        defer { s.invalidate() }
        let name = unique("resume")
        let data = bytes(150_000)
        PackStubProtocol.set(name, .init(body: data))
        let part = tempDir().appending(path: name + ".part")
        try data.prefix(50_000).write(to: part)
        let progress = Progress()
        try await s.fetch(URLRequest(url: url(name)), appendingTo: part, from: 50_000) { progress.add($0) }
        #expect(PackStubProtocol.ranges(name) == ["bytes=50000-"])
        #expect(try Data(contentsOf: part) == data)
        // Bytes appended by this call; the installer adds the offset.
        #expect(progress.values.last == 100_000)
    }

    @Test func aServerThatSendsEverythingStartsThePartFileOver() async throws {
        let s = stream()
        defer { s.invalidate() }
        let name = unique("restart")
        let data = bytes(90_000)
        PackStubProtocol.set(name, .init(body: data, honoursRange: false))
        let part = tempDir().appending(path: name + ".part")
        try Data(repeating: 0xEE, count: 20_000).write(to: part)
        let progress = Progress()
        try await s.fetch(URLRequest(url: url(name)), appendingTo: part, from: 20_000) { progress.add($0) }
        #expect(try Data(contentsOf: part) == data)
        // Offset plus the last report is the size of the part file.
        #expect(progress.values.last == 70_000)
    }

    @Test func missingAndRefusedFilesLeaveNoPartFile() async throws {
        let s = stream()
        defer { s.invalidate() }
        let dir = tempDir()
        let gone = unique("gone")
        await #expect(throws: PackError.missing(gone)) {
            try await s.fetch(URLRequest(url: url(gone)), appendingTo: dir.appending(path: gone + ".part"), from: 0) { _ in }
        }
        #expect(!FileManager.default.fileExists(atPath: dir.appending(path: gone + ".part").path))

        let refused = unique("refused")
        PackStubProtocol.set(refused, .init(body: Data("Server error".utf8), status: 503))
        await #expect(throws: PackError.badResponse("HTTP 503")) {
            try await s.fetch(URLRequest(url: url(refused)), appendingTo: dir.appending(path: refused + ".part"), from: 0) { _ in }
        }
        #expect(!FileManager.default.fileExists(atPath: dir.appending(path: refused + ".part").path))
    }

    @Test func aDroppedConnectionKeepsWhatArrived() async throws {
        let s = stream()
        defer { s.invalidate() }
        let name = unique("drop")
        let data = bytes(120_000)
        let part = tempDir().appending(path: name + ".part")
        PackStubProtocol.set(name, .init(body: data, dropAfter: 60_000, dropOnceWritten: part))
        await #expect(throws: (any Error).self) {
            try await s.fetch(URLRequest(url: url(name)), appendingTo: part, from: 0) { _ in }
        }
        #expect(try Data(contentsOf: part) == data.prefix(60_000))
    }

    @Test func cancellingStopsTheDownload() async throws {
        let s = stream()
        defer { s.invalidate() }
        let name = unique("stall")
        PackStubProtocol.set(name, .init(body: bytes(40_000), stalls: true))
        let part = tempDir().appending(path: name + ".part")
        let request = URLRequest(url: url(name))
        let task = Task { try await s.fetch(request, appendingTo: part, from: 0) { _ in } }
        try await Task.sleep(for: .milliseconds(300))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    /// The installer's rules over the real stream: a drop leaves a part file, the next install resumes with a
    /// Range request, and the file gets its final name only after the size and checksum pass.
    @Test func installResumesOverTheStream() async throws {
        let s = stream()
        defer { s.invalidate() }
        let name = unique("install")
        let data = bytes(180_000, seed: 17)
        let file = entry(name, data)
        let dir = tempDir()
        let transport = StreamTransport(stream: s)

        PackStubProtocol.set(name, .init(body: data, dropAfter: 90_000, dropOnceWritten: PackStore.partURL(file, in: dir)))
        await #expect(throws: (any Error).self) {
            try await PackStore.install(file, from: url(name), into: dir, transport: transport)
        }
        #expect(PackStore.state(of: file, in: dir) == .partial(90_000))

        PackStubProtocol.set(name, .init(body: data))
        let progress = Progress()
        try await PackStore.install(file, from: url(name), into: dir, transport: transport) { progress.add($0) }
        #expect(PackStubProtocol.ranges(name) == [nil, "bytes=90000-"])
        #expect(PackStore.state(of: file, in: dir) == .verified)
        #expect(try Data(contentsOf: dir.appending(path: name)) == data)
        #expect(progress.values.first == 90_000)
        #expect(progress.values.last == Int64(data.count))
    }

    /// A corrupted download is thrown away and fetched whole once more, as before.
    @Test func installRefetchesACorruptFileOverTheStream() async throws {
        let s = stream()
        defer { s.invalidate() }
        let name = unique("corrupt")
        let data = bytes(70_000, seed: 5)
        let file = entry(name, data)
        let dir = tempDir()
        var bad = data
        bad[bad.count / 2] ^= 0xFF
        PackStubProtocol.set(name, .init(body: bad))
        await #expect(throws: PackError.checksum(name)) {
            try await PackStore.install(file, from: url(name), into: dir, transport: StreamTransport(stream: s))
        }
        #expect(PackStubProtocol.ranges(name) == [nil, nil])
        #expect(PackStore.state(of: file, in: dir) == .missing)
    }

    @Test func retryDelaysGrowThenStop() {
        #expect(DetailRetry.delay(afterFailures: 1) == 5)
        #expect(DetailRetry.delay(afterFailures: 2) == 30)
        #expect(DetailRetry.delay(afterFailures: 3) == 120)
        #expect(DetailRetry.delay(afterFailures: 4) == nil)
        #expect(DetailRetry.delay(afterFailures: 0) == nil)
        #expect(DetailRetry.isFinal(PackError.missing("region-01.sqlite")))
        #expect(DetailRetry.isFinal(PackError.checksum("region-01.sqlite")))
        #expect(!DetailRetry.isFinal(PackError.badResponse("HTTP 503")))
        #expect(!DetailRetry.isFinal(URLError(.networkConnectionLost)))
    }
}
