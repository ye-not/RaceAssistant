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

extension PhoneScheduleSourceTests {
    @Test func partialAckIsBoundToRevisionEventTimeAndOffset() throws {
        let start = Date(timeIntervalSince1970: 1_800_000_017)
        let event = UUID()
        let revision = WatchRevision(source: UUID(), sequence: 3)
        let ten = WatchReminder(event: event, start: start, minutes: 10)
        let five = WatchReminder(event: event, start: start, minutes: 5)
        let stale = WatchReminder(event: event, start: start.addingTimeInterval(-60), minutes: 5)
        let signal = WatchReminder(event: event, start: start, minutes: 0)
        var delivery = PhoneWatchDelivery(token: "current", revision: revision, expected: [ten, five])
        let old = WatchReceipt(revision: WatchRevision(source: revision.source, sequence: 2), accepted: [ten])
        let wrongRevision = delivery.confirm(token: "current", allowed: true, receipt: old)
        #expect(!wrongRevision)
        let receipt = WatchReceipt(revision: revision, accepted: [ten, stale, signal])
        let wrongToken = delivery.confirm(token: "previous", allowed: true, receipt: receipt)
        #expect(!wrongToken)
        #expect(delivery.awaits("current"))
        #expect(delivery.accepted.isEmpty)
        let encoded = try JSONEncoder().encode(receipt)
        let decoded = try JSONDecoder().decode(WatchReceipt.self, from: encoded)
        let valid = delivery.confirm(token: "current", allowed: true, receipt: decoded)
        #expect(valid)
        #expect(delivery.accepted == [ten])
        #expect(ten.matches(start.addingTimeInterval(-600)))
        #expect(!ten.matches(start.addingTimeInterval(-601)))
        let duplicate = delivery.confirm(token: "current", allowed: true,
                                         receipt: WatchReceipt(revision: revision, accepted: [five]))
        #expect(!duplicate)
        #expect(!delivery.awaits("current"))
        #expect(delivery.accepted == [ten])
    }

    @Test func lossDenialAndOldAckKeepFallback() {
        let revision = WatchRevision(source: UUID(), sequence: 1)
        let reminder = WatchReminder(event: UUID(), start: .now, minutes: 1)
        let receipt = WatchReceipt(revision: revision, accepted: [reminder])
        for allowed in [true, false] {
            var delivery = PhoneWatchDelivery(token: "t", revision: revision, expected: [reminder])
            #expect(delivery.awaits("t"))
            #expect(delivery.accepted.isEmpty)
            let received = delivery.confirm(token: "t", allowed: allowed, receipt: allowed ? nil : receipt)
            #expect(received)
            #expect(delivery.accepted.isEmpty)
        }
    }

    @Test func revisionSurvivesReopeningPreferences() throws {
        let key = UUID().uuidString
        let first = try #require(UserDefaults(suiteName: key))
        defer { first.removePersistentDomain(forName: key) }
        let sent = try WatchRevision.next(in: first)
        let reopened = try #require(UserDefaults(suiteName: key))
        let retry = try WatchRevision.next(in: reopened)
        #expect(sent.source == retry.source)
        #expect(retry.sequence == sent.sequence + 1)
    }
}

extension PhoneScheduleSourceTests {
    @Test func interruptedRecoveryRetainsPreviousAndNewDelegations() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let ledger = DelegatedReminders(defaults: defaults)
        let old = UUID(), shared = UUID(), next = UUID()
        ledger.retain([old, shared], token: "first")
        let inFlight = ledger.entries
        ledger.retain([shared, next], token: "second")
        let reopened = try #require(UserDefaults(suiteName: suite))
        let recovered = DelegatedReminders(defaults: reopened)
        #expect(recovered.entries.count == 3)
        recovered.complete(inFlight)
        #expect(recovered.entries == [shared.uuidString: "second", next.uuidString: "second"])
        recovered.complete(inFlight)
        #expect(recovered.entries.count == 2)
        recovered.complete(recovered.entries)
        #expect(recovered.entries.isEmpty)
    }
}

extension PhoneScheduleSourceTests {
    @Test func carPlayOfflinePrefersAssignedStageAndSkipsEmptySchedules() {
        let now = Date(timeIntervalSinceReferenceDate: 820_000_000)
        let season = Season(year: 2027, championship: Championship(name: "Trial"))
        let role = Role(name: "Safety Car", shortName: "SC")
        let empty = Stage(name: "Empty", startDate: now, endDate: now, season: season)
        #expect(CarPlaySceneDelegate.selectStage([empty], now: now) == nil)
        let next = now.addingTimeInterval(172800)
        let assigned = Stage(name: "Work", startDate: next, endDate: next, season: season, myRole: role)
        assigned.scheduleEvents = [ScheduleEvent(title: "Race", plannedStart: next, plannedDuration: 20, stage: assigned)]
        let earlier = now.addingTimeInterval(86400)
        let spectator = Stage(name: "View", startDate: earlier, endDate: earlier, season: season)
        spectator.scheduleEvents = [ScheduleEvent(title: "Heat", plannedStart: earlier, plannedDuration: 10, stage: spectator)]
        #expect(CarPlaySceneDelegate.selectStage([empty, spectator, assigned], now: now) === assigned)
        #expect(CarPlaySceneDelegate.selectStage([empty, spectator], now: now) === spectator)
    }

    @Test func reconnectAfterLostAckAndRestartRejectsLateReceipts() throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let reminder = WatchReminder(event: UUID(), start: Date(), minutes: 5)
        let old = try WatchRevision.next(in: defaults)
        let lost = PhoneWatchDelivery(token: "lost", revision: old, expected: [reminder])
        #expect(lost.awaits("lost") && lost.accepted.isEmpty)
        let reopened = try #require(UserDefaults(suiteName: name))
        let new = try WatchRevision.next(in: reopened)
        var delivery = PhoneWatchDelivery(token: "new", revision: new, expected: [reminder])
        let late = WatchReceipt(revision: old, accepted: [reminder])
        let rejected = delivery.confirm(token: "lost", allowed: true, receipt: late)
        #expect(!rejected && delivery.accepted.isEmpty)
        let current = WatchReceipt(revision: new, accepted: [reminder])
        let first = delivery.confirm(token: "new", allowed: true, receipt: current)
        let replay = delivery.confirm(token: "new", allowed: true, receipt: current)
        #expect(first && !replay && delivery.accepted == [reminder])
    }
}

extension PhoneScheduleSourceTests {
    @Test func refreshSelectsSubscribedStageWithScheduleAndRespectsUnsubscribe() throws {
        let series = Championship(name: "Series")
        series.isFollowed = true
        let season = Season(year: 2027, championship: series)
        let stage = Stage(name: "Round", startDate: .now, endDate: .now, season: season)
        let empty = Stage(name: "No schedule", startDate: .now, endDate: .now, season: season)
        stage.scheduleEvents = [ScheduleEvent(title: "Race", plannedStart: .now, plannedDuration: 20, stage: stage)]
        var delivered = [Stage?]()
        for followed in [true, true, false] {
            series.isFollowed = followed
            try PhoneWatchConnectivityManager.routePreferredStage(fetch: { [empty, stage] }) { chosen, _ in
                delivered.append(chosen)
            }
        }
        try #require(delivered.count == 3)
        #expect(delivered[0] === stage)
        #expect(delivered[1] === stage)
        #expect(delivered[2] == nil)
    }
}
