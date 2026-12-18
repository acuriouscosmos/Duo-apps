import Foundation

/// Numbers runs of a background job so a run that finishes after a newer one started can be dropped
/// (audit B14: an older widget publish finishing last overwrote newer plan timings).
public struct RunGeneration: Sendable {
    public private(set) var current = 0

    public init() {}

    /// Starts a run and returns its number.
    public mutating func next() -> Int {
        current += 1
        return current
    }

    /// Whether `run` is still the newest.
    public func isCurrent(_ run: Int) -> Bool { run == current }
}
