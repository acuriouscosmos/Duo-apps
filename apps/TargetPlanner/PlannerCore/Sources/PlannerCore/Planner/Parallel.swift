import Dispatch
import Foundation

/// Independent per-item work spread over the processor's cores (code audit C14).
enum Parallel {
    /// Below this many items the split costs more than it saves.
    static let minimumCount = 512

    /// `count` results in index order: the same array `(0..<count).map(body)` gives, worked out in slices on
    /// several cores. `body` must depend on its index only.
    static func map<T: Sendable>(_ count: Int, slices: Int? = nil, _ body: @Sendable (Int) -> T) -> [T] {
        let cores = slices ?? ProcessInfo.processInfo.activeProcessorCount
        guard count >= minimumCount, cores > 1 else { return (0..<count).map(body) }
        // More slices than cores, so one slow slice (targets high in the sky take longer) doesn't hold a core idle.
        let pieces = min(cores * 4, count / 64)
        return withoutActuallyEscaping(body) { body in
            [T](unsafeUninitializedCapacity: count) { buffer, initialized in
                let out = Slot(base: buffer.baseAddress!)
                DispatchQueue.concurrentPerform(iterations: pieces) { p in
                    let lower = p * count / pieces, upper = (p + 1) * count / pieces
                    for i in lower..<upper { (out.base + i).initialize(to: body(i)) }
                }
                initialized = count
            }
        }
    }

    /// Each slice writes its own range of the output and no other, so sharing the pointer is safe.
    private struct Slot<T>: @unchecked Sendable {
        let base: UnsafeMutablePointer<T>
    }
}
