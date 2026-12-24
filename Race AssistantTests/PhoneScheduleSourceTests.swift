import Foundation
import Testing
@testable import Race_Assistant

// Exercise the selectors and payload used by sendPreferredStage without
// touching its shared SwiftData store or a live connectivity session.
@MainActor
struct PhoneScheduleSourceTests {
    @Test func workingStageRequiresSeriesAndAnAssignedRole() {
        let now = Date(timeIntervalSinceReferenceDate: 820_000_000)
        let series = Championship(name: "Series")
        let season = Season(year: 2026, championship: series)
        let role = Role(name: "Safety Car", shortName: "SC")
        let assigned = Stage(name: "Assigned", startDate: now, endDate: now,
                             season: season, myRole: role)
        assigned.scheduleEvents = [
            ScheduleEvent(title: "Race", plannedStart: now, plannedDuration: 20, stage: assigned)
        ]
        let orphan = Stage(name: "Orphan", startDate: now, endDate: now, myRole: role)
        #expect(SchedulePresentation.workingStage([orphan, assigned], now: now) === assigned)
        #expect(SchedulePresentation.todayStages([orphan], now: now).isEmpty)
        #expect(SchedulePresentation.workingStage([], now: now) == nil)
        #expect(SchedulePresentation.todayStages([], now: now).isEmpty)
    }

    @Test func availableStageWithNoEventsIsDistinctFromClearOnTheWire() throws {
        for available in [true, false] {
            let payload = WatchScheduleData(
                championshipName: available ? "Series" : "", seasonYear: available ? 2026 : 0,
                stageName: available ? "Round" : "", circuitName: "", myRole: "",
                events: [], stageAvailable: available
            )
            let data = try JSONEncoder().encode(payload)
            let fields = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            #expect(fields["stageAvailable"] as? Bool == available)
            let events = try #require(fields["events"] as? [Any])
            #expect(events.isEmpty)
        }
    }
}

extension PhoneScheduleSourceTests {
    @Test func failedReadNeverDeliversAClear() throws {
        enum ReadFailure: Error { case unavailable }
        var deliveries: [Stage?] = []
        func route(_ read: () throws -> [Stage]) throws {
            try PhoneWatchConnectivityManager.routePreferredStage(fetch: read) { stage, _ in
                deliveries.append(stage)
            }
        }
        let series = Championship(name: "Series")
        let season = Season(year: 2027, championship: series)
        let stage = Stage(name: "Round", startDate: .now, endDate: .now, season: season)
        stage.participation = .spectator
        stage.scheduleEvents = [ScheduleEvent(title: "Race", plannedStart: .now, plannedDuration: 20, stage: stage)]
        try route { [stage] }
        #expect(throws: ReadFailure.self) { try route { throw ReadFailure.unavailable } }
        #expect(deliveries.count == 1)
        #expect(deliveries.first! === stage)
        try route { [] }
        #expect(deliveries.count == 2)
        #expect(deliveries.last! == nil)
    }
}

extension PhoneScheduleSourceTests {
    @Test func generalOfficialSendsNoSpecializationCode() {
        let stage = Stage(name: "Round", startDate: .now, endDate: .now)
        stage.participation = .official
        #expect(PhoneWatchConnectivityManager.watchRole(for: stage).isEmpty)
        stage.myRole = Role(name: "Medical Car", shortName: "MC")
        #expect(PhoneWatchConnectivityManager.watchRole(for: stage) == "MC")
    }
}
