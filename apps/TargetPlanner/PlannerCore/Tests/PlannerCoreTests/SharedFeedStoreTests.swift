import Foundation
import Testing
@testable import PlannerCore

@Suite struct SharedFeedStoreTests {
    @Test func roundTripsAHeartbeat() throws {
        let store = SharedFeedStore(backend: MemoryBackend())
        let beat = Heartbeat(writtenAt: Date(timeIntervalSince1970: 1_797_000_000), count: 3)
        try store.write(beat, as: Heartbeat.key)
        #expect(try store.read(Heartbeat.self, from: Heartbeat.key) == beat)
    }

    @Test func overwriteKeepsTheLatestValue() throws {
        let store = SharedFeedStore(backend: MemoryBackend())
        try store.write(Heartbeat(writtenAt: .distantPast, count: 1), as: Heartbeat.key)
        try store.write(Heartbeat(writtenAt: .distantPast, count: 2), as: Heartbeat.key)
        #expect(try store.read(Heartbeat.self, from: Heartbeat.key)?.count == 2)
    }

    @Test func missingKeyReadsAsNil() throws {
        #expect(try SharedFeedStore(backend: MemoryBackend()).read(Heartbeat.self, from: "nothing") == nil)
    }

    @Test func unsignedAccessGroupIsRejected() {
        #expect(SharedFeedStore.validAccessGroup(".io.github.x.TargetPlanner.shared") == nil)
        #expect(SharedFeedStore.validAccessGroup("") == nil)
        #expect(SharedFeedStore.validAccessGroup("ABCDE12345.io.github.x.TargetPlanner.shared")
                == "ABCDE12345.io.github.x.TargetPlanner.shared")
    }
}
