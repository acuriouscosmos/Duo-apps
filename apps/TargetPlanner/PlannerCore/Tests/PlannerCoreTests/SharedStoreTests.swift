import Foundation
import Testing
@testable import PlannerCore

@Suite struct SharedStoreTests {
    private func tempStore() -> SharedStore {
        SharedStore(directory: FileManager.default.temporaryDirectory
            .appending(path: "SharedStoreTests-\(UUID().uuidString)"))
    }

    @Test func roundTripsAHeartbeat() throws {
        let store = tempStore()
        let beat = Heartbeat(writtenAt: Date(timeIntervalSince1970: 1_797_000_000), count: 3)
        try store.write(beat, as: Heartbeat.fileName)
        #expect(try store.read(Heartbeat.self, from: Heartbeat.fileName) == beat)
    }

    @Test func missingFileReadsAsNil() throws {
        #expect(try tempStore().read(Heartbeat.self, from: "nothing.json") == nil)
    }
}
