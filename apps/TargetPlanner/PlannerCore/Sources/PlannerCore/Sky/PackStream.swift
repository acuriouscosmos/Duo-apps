import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Streams one HTTP resource into a file in the pieces URLSession hands over (tens of kilobytes at a time), instead
/// of one byte at a time. The rules match the pack transport it replaced: a Range header when resuming, a 200 to a
/// ranged request starts the file over, a 404 is `PackError.missing`, any other status is `PackError.badResponse`.
/// Verification and resume decisions stay in `PackStore.install`.
public final class PackStream: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    /// One download. Touched only on the session's serial delegate queue after it is registered.
    private final class Job {
        let file: URL
        let offset: Int64
        let name: String
        let progress: @Sendable (Int64) -> Void
        var continuation: CheckedContinuation<Void, Error>?
        var handle: FileHandle?
        /// Added to the bytes written when reporting: 0 for a resumed (206) response, minus the offset when the
        /// server sent the whole file again, so the caller's "start + n" stays the size of the part file.
        var base: Int64 = 0
        var written: Int64 = 0
        var reported: Int64 = 0
        var failure: Error?

        init(file: URL, offset: Int64, name: String, progress: @escaping @Sendable (Int64) -> Void) {
            self.file = file
            self.offset = offset
            self.name = name
            self.progress = progress
        }
    }

    /// Progress is reported once per this many bytes, and once at the end.
    public static let progressStep: Int64 = 1 << 16

    private let lock = NSLock()
    private var jobs: [Int: Job] = [:]
    private var session: URLSession!

    public init(configuration: URLSessionConfiguration) {
        super.init()
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.name = "PackStream"
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
    }

    /// Lets the session go (it holds this object until then). Downloads in flight end with an error.
    public func invalidate() {
        session.invalidateAndCancel()
    }

    /// Appends the resource's bytes from `offset` onward to `file` (created if absent). `progress` gets the bytes
    /// appended so far, less the offset when the server restarted the file.
    public func fetch(_ request: URLRequest, appendingTo file: URL, from offset: Int64,
                      progress: @escaping @Sendable (Int64) -> Void) async throws {
        try Task.checkCancellation()
        var request = request
        if offset > 0 { request.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range") }
        let task = session.dataTask(with: request)
        let name = request.url?.lastPathComponent ?? ""
        let job = Job(file: file, offset: offset, name: name, progress: progress)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                job.continuation = c
                lock.lock()
                jobs[task.taskIdentifier] = job
                lock.unlock()
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    private func job(_ task: URLSessionTask) -> Job? {
        lock.lock()
        defer { lock.unlock() }
        return jobs[task.taskIdentifier]
    }

    /// Checks the status and opens the part file at its end.
    private static func open(_ job: Job, for response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else { throw PackError.badResponse("no HTTP response") }
        if http.statusCode == 404 { throw PackError.missing(job.name) }
        guard http.statusCode == 200 || http.statusCode == 206 else {
            throw PackError.badResponse("HTTP \(http.statusCode)")
        }
        let fm = FileManager.default
        // A 200 to a ranged request means the server sent the whole file: start the part file over.
        if http.statusCode == 200 || !fm.fileExists(atPath: job.file.path) {
            _ = fm.createFile(atPath: job.file.path, contents: nil)
        }
        let handle = try FileHandle(forWritingTo: job.file)
        try handle.seekToEnd()
        job.handle = handle
        job.base = http.statusCode == 206 ? 0 : -job.offset
    }

    // MARK: URLSessionDataDelegate

    public func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                           completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        guard let job = job(dataTask) else {
            completionHandler(.cancel)
            return
        }
        do {
            try Self.open(job, for: response)
            completionHandler(.allow)
        } catch {
            job.failure = error
            completionHandler(.cancel)
        }
    }

    public func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let job = job(dataTask), job.failure == nil else { return }
        guard let handle = job.handle else {
            // Bytes before a response was accepted: nothing can be written safely.
            job.failure = PackError.badResponse("no HTTP response")
            dataTask.cancel()
            return
        }
        do {
            try handle.write(contentsOf: data)
            job.written += Int64(data.count)
            if job.written - job.reported >= Self.progressStep {
                job.reported = job.written
                job.progress(job.written + job.base)
            }
        } catch {
            job.failure = error
            dataTask.cancel()
        }
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let job = jobs.removeValue(forKey: task.taskIdentifier)
        lock.unlock()
        guard let job else { return }
        try? job.handle?.close()
        let continuation = job.continuation
        job.continuation = nil
        if let failure = job.failure {
            continuation?.resume(throwing: failure)
        } else if let error {
            let cancelled = (error as NSError).domain == NSURLErrorDomain && (error as NSError).code == NSURLErrorCancelled
            continuation?.resume(throwing: cancelled ? CancellationError() : error)
        } else if job.handle == nil {
            continuation?.resume(throwing: PackError.badResponse("no HTTP response"))
        } else {
            job.progress(job.written + job.base)
            continuation?.resume()
        }
    }
}

/// When a failed detail download tries again by itself (the part file resumes, so nothing is fetched twice).
public enum DetailRetry {
    /// Waits before the first, second and third retry of the same file.
    public static let delays: [TimeInterval] = [5, 30, 120]

    /// Seconds to wait after `failures` failures in a row (1 = the first), or nil when it should stop and show
    /// the failure. A success starts the count again.
    public static func delay(afterFailures failures: Int) -> TimeInterval? {
        guard failures >= 1, failures <= delays.count else { return nil }
        return delays[failures - 1]
    }

    /// Failures that a retry cannot cure: the file is not on the release, or it failed its checksum twice.
    public static func isFinal(_ error: Error) -> Bool {
        switch error as? PackError {
        case .missing, .checksum: true
        default: false
        }
    }
}
