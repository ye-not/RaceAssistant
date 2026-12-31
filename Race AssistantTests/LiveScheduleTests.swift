#if DEBUG && targetEnvironment(simulator)
import Foundation
import SwiftData
import Testing
@testable import Race_Assistant

@MainActor
struct LiveScheduleTests {
    // Read only. The publisher runs independently. Use a disposable simulator.
    @Test(.enabled(if: ["1", "local"].contains(ProcessInfo.processInfo.environment["RA_LIVE_006"] ?? "")))
    func liveScheduleLifecycle() async throws {
        let base: URL
        if ProcessInfo.processInfo.environment["RA_LIVE_006"] == "local" {
            base = try #require(URL(string: "http://127.0.0.1:18526"))
        } else {
            base = try #require(ContentAPI.endpoint(""))
            try #require(base.scheme == "https")
        }
        let store = try ModelContainer(for: AppModelContainer.schema,
                                       configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
        let context = store.mainContext
        let championship = Championship(name: "TEST")
        championship.contentID = "series:70194439-d40c-4e1a-bbfa-a083f465a865"
        let circuit = Circuit(name: "TEST")
        circuit.contentID = "circuit:37b35f0b-ec54-4cb3-aa20-fd02576db602"
        let season = Season(year: 2027, championship: championship)
        context.insert(season)
        context.insert(circuit)
        season.name = "TEST RA-INFRA-006"
        try context.save()
        let defaults = UserDefaults.standard
        let evidence = defaults.stringArray(forKey: "schedule.seed.ids")
        defer { defaults.set(evidence, forKey: "schedule.seed.ids") }
        ScheduleIndex.rememberSeed([season, championship, circuit], defaults: defaults)
        let sync = ScheduleSync()
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        func waitFor(_ phase: String, _ ready: () throws -> Bool) async throws {
            let deadline = ContinuousClock.now.advanced(by: .seconds(220))
            var attempts = 0
            repeat {
                attempts += 1
                await sync.discover(context, base: base, session: session)
                if try ready() {
                    print("RA006 \(phase) attempts=\(attempts)")
                    return
                }
                try await Task.sleep(for: .seconds(4))
            } while ContinuousClock.now < deadline
            Issue.record("Missing \(phase), \(sync.discoveryMessage ?? "no response")")
            throw OfficialSchedule.Failure.unavailable
        }
        try await waitFor("published") { season.stages.first?.officialSnapshot != nil }
        let stage = try #require(season.stages.first)
        let event = try #require(stage.scheduleEvents.first)
        func snapshot() throws -> OfficialSchedule {
            try JSONDecoder().decode(OfficialSchedule.self, from: #require(stage.officialSnapshot))
        }
        let first = try snapshot()
        try #require(first.version == 1 && first.series == season.name)
        #expect(!stage.followsStage && !stage.pinnedToCalendar)
        let initialTime = event.plannedStart
        stage.personalNote = "Local test note"
        event.actualStart = initialTime
        try context.save()
        try await waitFor("updated") { try snapshot().version == 2 }
        let second = try snapshot()
        #expect(second.id == first.id && second.versionId != first.versionId)
        #expect(event.plannedStart.timeIntervalSince(initialTime) == 3600)
        let saved = stage.officialSnapshot
        let offline = try #require(URL(string: "http://127.0.0.1:1"))
        await sync.discover(context, base: offline)
        #expect(stage.officialSnapshot == saved && stage.personalNote == "Local test note")
        try await waitFor("withdrawn") {
            sync.status[stage.persistentModelID] == ScheduleSync.message(OfficialSchedule.Failure.withdrawn)
        }
        #expect(stage.officialSnapshot == saved && stage.personalNote == "Local test note")
        #expect(season.stages.count == 1 && stage.scheduleEvents.count == 1)
        #expect(stage.scheduleEvents.first === event && event.actualStart == initialTime)

        // A second client has never downloaded this schedule and lacks the test season.
        let empty = try ModelContainer(for: AppModelContainer.schema,
                                      configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
        let fresh = ScheduleSync()
        await fresh.discover(empty.mainContext, base: base, session: session)
        let count = try empty.mainContext.fetchCount(FetchDescriptor<Stage>())
        #expect(count == 0)
        print("RA006 fresh client: \(fresh.discoveryMessage ?? "no response")")
    }
}
#endif
