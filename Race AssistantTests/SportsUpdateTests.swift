import Foundation
import SwiftData
import Testing
@testable import Race_Assistant

@MainActor
struct SportsUpdateTests {
    private let id = UUID()
    private let race = OfficialSchedule.Row(id: UUID(), title: "Sprint", start: "09:00:00", end: "09:15:00",
                                          next_day: false, minutes: 15, roles: ["SC"], classes: ["GT4"], kind: "race", venue: "Pit")

    private func edition(_ n: Int, _ rows: [OfficialSchedule.Row]) -> OfficialSchedule {
        OfficialSchedule(schemaVersion: 2, version: n, id: id, versionId: UUID(),
                         series: "Series", stage: "Round", day: "2027-01-03", zone: "UTC", rows: rows)
    }

    private func fixture() throws -> (ModelContainer, Stage, Role, RaceClass) {
        let config = ModelConfiguration(isStoredInMemoryOnly: true)
        let store = try ModelContainer(for: Stage.self, configurations: config)
        let series = Championship(name: "Series")
        series.isFollowed = true
        let season = Season(year: 2027, championship: series)
        let stage = Stage(name: "Round", startDate: .now, endDate: .now, season: season)
        let role = Role(name: "Safety Car", shortName: "SC")
        let gt = RaceClass(name: "GT4", shortName: "GT4")
        let context = store.mainContext
        context.insert(series)
        context.insert(season)
        context.insert(stage)
        context.insert(role)
        context.insert(gt)
        try context.save()
        return (store, stage, role, gt)
    }

    @Test func overlappingSubscriptionsAndReplay() throws {
        let (store, stage, role, gt) = try fixture()
        let context = store.mainContext
        let first = edition(1, [race])
        let initial = try first.applyWithSummary(to: stage, context: context)
        #expect(initial.isEmpty)
        let event = try #require(stage.scheduleEvents.first)
        #expect(event.isRace && event.eventRoles.first?.role === role && event.eventClasses.first?.raceClass === gt)
        var changed = race
        changed.venue = "Grid"
        let second = edition(2, [changed])
        let follow = try second.applyWithSummary(to: stage, context: context)
        #expect(follow.count == 1)
        stage.participation = .spectator
        try context.save()
        let third = edition(3, [race])
        let overlap = try third.applyWithSummary(to: stage, context: context)
        #expect(overlap.count == 1)
        let replay = try third.applyWithSummary(to: stage, context: context)
        #expect(replay.isEmpty)
        let typo = OfficialSchedule.Row(id: race.id, title: "Sprint!", start: race.start, end: race.end,
                                       next_day: false, minutes: 15, roles: ["SC"], classes: ["GT4"], kind: "race", venue: "Pit")
        let silent = try edition(4, [typo]).applyWithSummary(to: stage, context: context)
        #expect(silent.isEmpty)
    }

    @Test func beforeAndAfterAudience() throws {
        let (store, stage, role, gt) = try fixture()
        let context = store.mainContext
        var assigned = race
        assigned.kind = "practice"
        var unassigned = assigned
        unassigned.roles = []
        unassigned.classes = []
        try edition(1, [assigned]).apply(to: stage, context: context)
        for n in 0..<4 {
            stage.participation = n < 2 ? .official : .athlete
            stage.myRole = n == 1 ? role : nil
            stage.participationClasses = n == 3 ? [gt] : []
            try context.save()
            let loss = try edition(2 + 2*n, [unassigned]).applyWithSummary(to: stage, context: context)
            #expect(loss.count == 1)
            let gain = try edition(3 + 2*n, [assigned]).applyWithSummary(to: stage, context: context)
            #expect(gain.count == 1)
        }
        let replacement = OfficialSchedule.Row(id: UUID(), title: "New", start: race.start, end: race.end,
                                              next_day: false, minutes: 15, classes: ["GT4"])
        let changes = try edition(10, [replacement]).applyWithSummary(to: stage, context: context)
        #expect(changes.count == 2)
    }

    @Test func rejectSameScheduleOnAnotherStage() throws {
        let (store, stage, _, _) = try fixture()
        let context = store.mainContext
        let other = Stage(name: "Other", startDate: .now, endDate: .now)
        context.insert(other)
        try context.save()
        try edition(1, [race]).apply(to: stage, context: context)
        let duplicate = edition(2, [race])
        #expect(throws: OfficialSchedule.Failure.conflict) {
            try duplicate.applyWithSummary(to: other, context: context)
        }
        #expect(other.scheduleEvents.isEmpty && other.officialSnapshot == nil)
        #expect(stage.scheduleEvents.count == 1 && !context.hasChanges)
        try duplicate.apply(to: stage, context: context)
    }

    @Test func rejectUnsafeMappings() throws {
        let (store, stage, _, _) = try fixture()
        let context = store.mainContext
        var item = race
        item.isPublic = false
        #expect(throws: Error.self) { try edition(1, [item]).validated() }
        item = race
        item.roles = ["UNKNOWN"]
        #expect(throws: Error.self) { try edition(1, [item]).apply(to: stage, context: context) }
        context.insert(Role(name: "Another", shortName: "SC"))
        try context.save()
        #expect(throws: Error.self) { try edition(1, [race]).apply(to: stage, context: context) }
        #expect(stage.scheduleEvents.isEmpty && stage.officialSnapshot == nil)
    }

    @Test func legacyAndEditedRowsAreNotOverwritten() throws {
        let (store, stage, _, _) = try fixture()
        let context = store.mainContext
        let personal = ScheduleEvent(title: race.title, plannedStart: .now, plannedDuration: 5, stage: stage)
        context.insert(personal)
        try context.save()
        #expect(throws: Error.self) { try edition(1, [race]).apply(to: stage, context: context) }
        #expect(personal.officialSessionID == nil)
        personal.title = "Private"
        try context.save()
        try edition(1, [race]).apply(to: stage, context: context)
        let event = try #require(stage.scheduleEvents.first { $0.officialSessionID != nil })
        event.isRace = false
        try context.save()
        #expect(throws: Error.self) { try edition(2, [race]).applyWithSummary(to: stage, context: context) }
        #expect(!event.isRace && personal.title == "Private")
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["RA_LOCAL_SPORT_ID"] != nil))
    func localPublication() async throws {
        let (store, stage, role, gt) = try fixture()
        let key = try #require(UUID(uuidString: ProcessInfo.processInfo.environment["RA_LOCAL_SPORT_ID"] ?? ""))
        let endpoint = URL(string: "http://127.0.0.1:58405")!
        let value = try await OfficialSchedule.fetch(from: endpoint, id: key)
        let row = try #require(value.rows.first { $0.kind == "race" && $0.venue == "Pit" })
        try value.apply(to: stage, context: store.mainContext)
        let event = try #require(stage.scheduleEvents.first { $0.officialSessionID == row.id })
        #expect(event.isRace && event.eventRoles.first?.role === role && event.eventClasses.first?.raceClass === gt)
        let saved = stage.officialSnapshot
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [OfflineScheduleProtocol.self]
        let offline = URLSession(configuration: config)
        defer { offline.invalidateAndCancel() }
        do {
            _ = try await OfficialSchedule.fetch(from: endpoint, id: key, previous: value, session: offline)
            Issue.record("Expected an offline error")
        } catch let error as URLError {
            #expect(error.code == .notConnectedToInternet)
        }
        #expect(stage.officialSnapshot == saved)
        let coordinator = ScheduleSync()
        let stageKey = stage.persistentModelID
        await coordinator.refresh(stage, context: store.mainContext, manual: false, base: endpoint, session: offline)
        let failure = coordinator.status[stageKey]
        #expect(failure == ScheduleSync.message(URLError(.notConnectedToInternet)))
        await coordinator.refresh(stage, context: store.mainContext, manual: false, base: endpoint)
        #expect(coordinator.status[stageKey] == failure)
        await coordinator.refresh(stage, context: store.mainContext, manual: true, base: endpoint)
        #expect(coordinator.status[stageKey] == String(localized: "Расписание актуально"))
        #expect(coordinator.last(stage) != nil && stage.officialSnapshot == saved)
        let next = try await OfficialSchedule.fetch(from: endpoint, id: key, previous: value)
        let replay = try next.applyWithSummary(to: stage, context: store.mainContext)
        #expect(replay.isEmpty)
        #expect(stage.scheduleEvents.filter { $0.officialSessionID == row.id }.count == 1)
        #expect(stage.scheduleEvents.contains { $0 === event })
    }
}

extension SportsUpdateTests {
    @Test func personalPlanSurvivesPublicationAndReplay() throws {
        let (store, stage, _, _) = try fixture()
        let context = store.mainContext
        let entry = PersonalPlan(title: "Travel", start: stage.startDate.addingTimeInterval(-172800))
        entry.stage = stage
        entry.note = "Synthetic"
        stage.personalNote = "Travel"
        stage.personalLinks = "https://example.org"
        context.insert(entry)
        try context.save()
        let id = entry.planID
        _ = try edition(1, [race]).apply(to: stage, context: context)
        var row = race
        row.venue = "Grid"
        let changed = edition(2, [row])
        _ = try changed.apply(to: stage, context: context)
        _ = try changed.apply(to: stage, context: context)
        let items = try ModelContext(store).fetch(FetchDescriptor<PersonalPlan>())
        #expect(items.count == 1 && items.first?.planID == id)
        #expect(items.first?.stage?.personalNote == "Travel" && items.first?.stage?.personalLinks == "https://example.org")
        #expect(items.first?.note == "Synthetic" && items.first?.stage?.name == stage.name)
        #expect(stage.scheduleEvents.count == 1)
    }
}

extension SportsUpdateTests {
    @Test func cancelRestoreAndMoveWithoutLosingIdentity() throws {
        let (store, stage, role, gt) = try fixture()
        let context = store.mainContext
        stage.myRole = role
        stage.followsStage = true
        stage.participationClasses = [gt]
        stage.notificationMode = .all
        stage.stageRemind5Minutes = true
        try context.save()
        let extra = OfficialSchedule.Row(id: UUID(), title: "Briefing", start: "08:00:00", end: "08:10:00",
                                         next_day: false, minutes: 10)
        try edition(1, [race]).apply(to: stage, context: context)
        let event = try #require(stage.scheduleEvents.first)
        let key = event.notificationID
        let actual = event.plannedStart
        let alerts = NotificationManager.shared
        let early = actual.addingTimeInterval(-600)
        #expect(alerts.futureOffsets(for: event, now: early) == [0, 5])
        #expect(alerts.futureOffsets(for: event, now: actual).isEmpty)
        let signature = CarPlaySceneDelegate.scheduleSignature(stage)
        event.actualStart = actual
        try context.save()
        try edition(2, [race, extra]).apply(to: stage, context: context)
        #expect(ScheduleReceipt.read(stage.officialSnapshot)?.changes.map(\.id) == [extra.id])
        try edition(3, [extra]).apply(to: stage, context: context)
        #expect(event.status == "officialCancelled")
        #expect(alerts.futureOffsets(for: event, now: early).isEmpty)
        #expect(CarPlaySceneDelegate.scheduleSignature(stage) != signature)
        #expect(CarPlaySceneDelegate.statusLabel(event) == "Отменено")
        let before = try #require(ScheduleReceipt.read(stage.officialSnapshot))
        #expect(before.changes.count == 1 && before.changes.first?.after == nil)
        let moved = OfficialSchedule.Row(id: race.id, title: "Final", start: "10:00:00", end: "10:25:00",
                                         next_day: false, minutes: 25, kind: "race")
        let revision = OfficialSchedule(schemaVersion: 2, version: 4, id: id, versionId: UUID(),
            series: "Series", stage: "Round", day: "2027-01-04", zone: "Asia/Tokyo", rows: [extra, moved])
        try revision.apply(to: stage, context: context)
        let receipt = try #require(ScheduleReceipt.read(stage.officialSnapshot))
        #expect(receipt.received >= before.received && receipt.changes.count == 2)
        #expect(receipt.changes.contains { $0.before?.row.start == "08:00:00" && $0.after?.zone == "Asia/Tokyo" })
        #expect(event.status == "scheduled" && event.notificationID == key && stage.scheduleEvents.count == 2)
        #expect(alerts.futureOffsets(for: event, now: actual) == [0, 5])
        let fire = event.plannedStart.addingTimeInterval(-300)
        var abroad = Calendar(identifier: .gregorian)
        abroad.timeZone = try #require(TimeZone(identifier: "America/New_York"))
        #expect(abroad.date(from: NotificationManager.triggerComponents(for: fire)) == fire)
        #expect(event.actualStart == actual && event.title == "Final" && event.plannedDuration == 25)
        #expect(event.eventClasses.isEmpty && stage.participationClasses.first === gt)
        #expect(stage.followsStage && stage.myRole === role && stage.notificationMode == .all && stage.stageRemind5Minutes)
        #expect(stage.scheduleTimeZoneIdentifier == "Asia/Tokyo")
        #expect(Calendar.current.component(.day, from: stage.startDate) == 4 && stage.endDate == stage.startDate)
        #expect(event.plannedStart == ISO8601DateFormatter().date(from: "2027-01-04T01:00:00Z"))
        let data = stage.officialSnapshot
        let replay = try revision.apply(to: stage, context: context)
        #expect(!replay && data == stage.officialSnapshot)
    }
}

extension SportsUpdateTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["RA_LOCAL_FIRST_RELEASE"] != nil))
    func foregroundCatchUpAndUnknownRelease() async throws {
        let env = ProcessInfo.processInfo.environment
        let key = try #require(UUID(uuidString: env["RA_LOCAL_SPORT_ID"] ?? ""))
        let release = try #require(UUID(uuidString: env["RA_LOCAL_FIRST_RELEASE"] ?? ""))
        let base = URL(string: "http://127.0.0.1:58405")!
        let current = try await OfficialSchedule.fetch(from: base, id: key)
        let row = try #require(current.rows.first)
        let old = OfficialSchedule.Row(id: row.id, title: "Race", start: "08:00:00", end: "08:15:00",
                                       next_day: false, minutes: 15)
        for version in [UUID(), release] {
            let (store, stage, role, _) = try fixture()
            let context = store.mainContext
            let first = OfficialSchedule(schemaVersion: 2, version: 1, id: key, versionId: version,
                series: "Series", stage: "Round", day: "2027-01-03", zone: "UTC", rows: [old])
            try first.apply(to: stage, context: context)
            let data = stage.officialSnapshot
            let event = try #require(stage.scheduleEvents.first)
            let coordinator = ScheduleSync()
            await coordinator.refresh(stage, context: context, manual: false, base: base)
            if version == release {
                #expect(stage.scheduleEvents.count == 1 && stage.scheduleEvents.first === event)
                #expect(event.isRace && event.eventRoles.first?.role === role)
                let receipt = try #require(ScheduleReceipt.read(stage.officialSnapshot))
                #expect(receipt.changes.first?.before?.row == old && receipt.changes.first?.after?.row == row)
            } else {
                #expect(stage.officialSnapshot == data && !event.isRace)
                #expect(coordinator.status[stage.persistentModelID] == ScheduleSync.message(OfficialSchedule.Failure.unavailable))
            }
        }
    }
}

extension SportsUpdateTests {
    @Test func activeRaceCannotBeReclassifiedOrCancelled() throws {
        let (store, stage, _, _) = try fixture()
        let context = store.mainContext
        try edition(1, [race]).apply(to: stage, context: context)
        let event = try #require(stage.scheduleEvents.first)
        let original = stage.officialSnapshot
        var changed = race
        changed.kind = "other"
        event.status = "red_flag"
        try context.save()
        #expect(throws: Error.self) { try edition(2, [changed]).apply(to: stage, context: context) }
        #expect(event.isRace && event.status == "red_flag" && stage.officialSnapshot == original)
        event.status = "scheduled"
        let period = SafetyCarPeriod(startedAt: .now, scheduleEvent: event)
        context.insert(period)
        try context.save()
        let replacement = OfficialSchedule.Row(id: UUID(), title: "Test", start: "09:00:00",
                                                end: "09:15:00", next_day: false, minutes: 15)
        #expect(throws: Error.self) { try edition(3, [replacement]).apply(to: stage, context: context) }
        #expect(stage.scheduleEvents.count == 1 && period.isActive && event.status == "scheduled")
        #expect(stage.officialSnapshot == original)
    }
}
