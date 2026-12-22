import Network
import Observation
import PlannerCore
import SwiftUI
import UIKit

/// The real-sky pictures of targets: downloads the thumbnails once, hands them out decoded, and fetches a page's wide
/// picture when the page opens. The switch in Settings, Appearance turns them off and deletes nothing; Storage deletes.
@MainActor @Observable
final class TargetImageModel {
    /// The `UserDefaults` key of the switch (`@AppStorage`). A look, so it is not in `PlannerSettings`.
    nonisolated static let key = "targetPictures"

    enum Status: Equatable {
        case idle
        case waitingForWiFi
        case downloading(done: Int64, total: Int64)
        case retrying
        case ready
        case failed(String)
    }

    private(set) var status = Status.idle
    /// Bytes of the thumbnails on this phone.
    private(set) var bytesOnDisk: Int64 = 0

    @ObservationIgnored private let store = TargetImageStore()
    @ObservationIgnored private let thumbnails = NSCache<NSString, UIImage>()
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private let pathMonitor = NWPathMonitor()
    @ObservationIgnored private var online = true
    @ObservationIgnored private var unmetered = true
    /// Storage's "Use cellular data for packs".
    @ObservationIgnored var cellularAllowed: () -> Bool = { false }

    private static var directory: URL { TargetImageRelease.directory(in: .applicationSupportDirectory) }
    private static var isOn: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }

    init() {
        thumbnails.countLimit = 300
        let dir = Self.directory
        if let file = TargetImageFiles.savedManifest(in: dir)?.thumbs, PackStore.state(of: file, in: dir) == .verified {
            bytesOnDisk = file.bytes
        }
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied, unmetered = online && !path.isExpensive
            Task { @MainActor in self?.networkChanged(online: online, unmetered: unmetered) }
        }
        pathMonitor.start(queue: DispatchQueue(label: "TargetImages.path"))
    }

    // MARK: Pictures

    /// A thumbnail already decoded, so a row that scrolls back does not flicker.
    func cachedThumbnail(_ id: String) -> UIImage? { thumbnails.object(forKey: id as NSString) }

    func thumbnail(_ id: String) async -> UIImage? {
        guard status == .ready else { return nil }
        if let image = cachedThumbnail(id) { return image }
        guard let image = await store.thumbnail(id) else { return nil }
        thumbnails.setObject(image, forKey: id as NSString)
        return image
    }

    func source(_ id: String) async -> TargetImageSource? {
        guard status == .ready else { return nil }
        return await store.entry(id)?.source
    }

    /// The page's wide picture: from the cache, else fetched. Nil without a signal; the page keeps the thumbnail.
    func banner(_ id: String) async -> UIImage? {
        guard status == .ready, let banner = await store.entry(id)?.banner else { return nil }
        return await TargetBannerFetcher.image(banner)
    }

    // MARK: Download

    /// Opens the thumbnails, downloading them first when the switch is on and the connection is allowed.
    func start() {
        guard Self.isOn, task == nil, status != .ready else { return }
        task = Task {
            await run()
            task = nil
        }
    }

    private func run() async {
        let dir = Self.directory
        do {
            if let file = TargetImageFiles.savedManifest(in: dir)?.thumbs, PackStore.state(of: file, in: dir) == .verified {
                try await open(file, in: dir)
                return
            }
        } catch {
            status = .failed(error.localizedDescription)
            return
        }
        var failures = 0
        while !Task.isCancelled {
            guard online, unmetered || cellularAllowed() else {
                status = .waitingForWiFi
                return
            }
            do {
                try TargetImageFiles.prepare(dir)
                guard let file = try await TargetImageFiles.manifest(in: dir).thumbs else {
                    throw PackError.missing(TargetImageRelease.thumbsFile)
                }
                status = .downloading(done: 0, total: file.bytes)
                try await PackStore.install(file, from: TargetImageRelease.url(file.name), into: dir,
                                            transport: URLSessionPackTransport(allowsCellular: cellularAllowed())) { [weak self] done in
                    Task { @MainActor in
                        guard let self, case .downloading = self.status else { return }
                        self.status = .downloading(done: min(done, file.bytes), total: file.bytes)
                    }
                }
                if Task.isCancelled { return }
                try await open(file, in: dir)
                return
            } catch {
                if Task.isCancelled { return }
                failures += 1
                guard !DetailRetry.isFinal(error), let wait = DetailRetry.delay(afterFailures: failures) else {
                    status = .failed(error.localizedDescription)
                    return
                }
                status = .retrying
                try? await Task.sleep(for: .seconds(wait))
            }
        }
    }

    private func open(_ file: PackManifest.File, in dir: URL) async throws {
        try await store.open(dir.appending(path: file.name))
        bytesOnDisk = file.bytes
        status = .ready
    }

    private func networkChanged(online: Bool, unmetered: Bool) {
        self.online = online
        self.unmetered = unmetered
        retryIfStopped()
    }

    /// The app came to the front, the network changed or cellular was allowed: a download that stopped goes on
    /// (the part file resumes).
    func retryIfStopped() {
        switch status {
        case .idle, .waitingForWiFi, .failed: start()
        default: break
        }
    }

    /// Removes the thumbnails from the phone and switches the pictures off, so they do not come straight back.
    func delete() async {
        UserDefaults.standard.set(false, forKey: Self.key)
        let running = task
        running?.cancel()
        await running?.value
        await store.close()
        thumbnails.removeAllObjects()
        try? FileManager.default.removeItem(at: Self.directory)
        bytesOnDisk = 0
        status = .idle
    }
}

/// Owns the reader and decodes away from the main thread.
private actor TargetImageStore {
    private var reader: TargetImageReader?

    func open(_ url: URL) throws { reader = try TargetImageReader(url: url) }
    func close() { reader = nil }
    func entry(_ id: String) -> TargetImageReader.Entry? { reader?.entry(id) }

    func thumbnail(_ id: String) -> UIImage? {
        guard let data = reader?.entry(id)?.thumbnail else { return nil }
        return UIImage(data: data)?.preparingForDisplay()
    }
}

/// The release's manifest beside the thumbnails.
private nonisolated enum TargetImageFiles {
    static func prepare(_ dir: URL) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var root = dir.deletingLastPathComponent()
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? root.setResourceValues(values)
    }

    static func savedManifest(in dir: URL) -> TargetImageManifest? {
        (try? Data(contentsOf: dir.appending(path: "manifest.json")))
            .flatMap { try? JSONDecoder().decode(TargetImageManifest.self, from: $0) }
    }

    @concurrent
    static func manifest(in dir: URL) async throws -> TargetImageManifest {
        if let saved = savedManifest(in: dir) { return saved }
        let (data, response) = try await URLSessionPackTransport.session.data(from: TargetImageRelease.url("manifest.json"))
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 404 { throw PackError.missing("manifest.json") }
        guard status == 200 else { throw PackError.badResponse("manifest HTTP \(status)") }
        let manifest = try JSONDecoder().decode(TargetImageManifest.self, from: data)
        try data.write(to: dir.appending(path: "manifest.json"), options: .atomic)
        return manifest
    }
}

/// Page pictures: one HTTP Range request each, kept in the map's on-demand cache (oldest used first to go).
private nonisolated enum TargetBannerFetcher {
    @concurrent
    static func image(_ banner: TargetBanner) async -> UIImage? {
        let dir = SurveyTileFetcher.cacheDirectory
        let file = dir.appending(path: banner.cacheName)
        if let data = try? Data(contentsOf: file), banner.matches(data) {
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
            return UIImage(data: data)?.preparingForDisplay()
        }
        var request = URLRequest(url: TargetImageRelease.url(TargetImageRelease.bannersFile))
        request.setValue(banner.rangeHeader, forHTTPHeaderField: "Range")
        guard let (bytes, response) = try? await SurveyTileFetcher.session.bytes(for: request) else { return nil }
        guard TargetBanner.accepts(status: (response as? HTTPURLResponse)?.statusCode ?? 0) else {
            bytes.task.cancel()
            return nil
        }
        var data = Data(capacity: banner.length)
        do {
            for try await byte in bytes { data.append(byte) }
        } catch {
            return nil
        }
        guard banner.matches(data) else { return nil }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
        return UIImage(data: data)?.preparingForDisplay()
    }
}
