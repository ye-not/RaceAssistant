import Foundation
import SwiftData
import Testing
@testable import Race_Assistant

@MainActor
struct RATSTests {
    @Test func calendarAndAudience() throws {
        let run = try TestSeries(now: .now)
        let current = run.stage
        #expect(run.stages.map { $0.circuit?.name } == ["ADM Raceway", "Moscow Raceway", "Igora Drive"])
        #expect(run.stages[0].endDate < run.start && run.stages[2].startDate > run.start)
        #expect(current.startDate <= run.start && current.endDate > run.start)
        #expect(current.effectiveConfiguration?.schemeData?.isEmpty == false)
        #expect(current.season?.championship?.logoData?.isEmpty == false)
        #expect(Set(current.availableClasses.map(\.shortName)) == ["RATS GT", "RATS Touring"])
        let rows = current.scheduleEvents.filter { $0.officialSessionID != nil }.sorted { $0.plannedStart < $1.plannedStart }
        #expect(rows.prefix(4).map { $0.plannedStart.timeIntervalSince(run.start) } == [60, 300, 600, 900])
        #expect(NotificationManager.shared.spectatorStartEnabled(for: rows[0], stage: current))
        #expect(rows.contains { $0.title.contains("зрителей") && $0.eventRoles.isEmpty })
        #expect(CarPlaySceneDelegate.selectStage(run.stages, now: run.start) === current)
        var selected: Stage?
        try PhoneWatchConnectivityManager.routePreferredStage(fetch: { run.stages }) { stage, _ in selected = stage }
        #expect(selected === current)
        current.participation = .official
        let roles = try run.container.mainContext.fetch(FetchDescriptor<Role>())
        #expect(Set(roles.map(\.shortName)) == ["SC", "LC", "MC", "КСК", "TI", "RC"])
        for role in roles where ["SC", "LC", "MC", "КСК"].contains(role.shortName) {
            current.myRole = role
            #expect(SchedulePresentation.relevant(rows[2], stage: current))
            #expect(SchedulePresentation.relevant(rows[1], stage: current) == (role.shortName != "КСК"))
        }
    }

    @Test func publicationsAndRestart() throws {
        let run = try TestSeries(now: .now)
        let stage = run.stage
        let gt = try #require(stage.scheduleEvents.first { $0.officialSessionID == TestSeries.key(3) })
        let id = gt.notificationID
        let original = gt.plannedStart
        let count = stage.scheduleEvents.count
        for change in TestSeries.Change.allCases {
            let lines = try run.update(change)
            #expect(lines.count == 1)
            let repeated = try run.update(change)
            #expect(repeated.isEmpty)
        }
        #expect(gt.notificationID == id && gt.plannedStart == original.addingTimeInterval(180))
        let cancelled = try #require(stage.scheduleEvents.first { $0.officialSessionID == TestSeries.key(4) })
        #expect(cancelled.status == "officialCancelled")
        #expect(CarPlaySceneDelegate.statusLabel(cancelled) == "Отменено")
        #expect(!SchedulePresentation.events(stage).contains { $0 === cancelled })
        #expect(!NotificationManager.shared.spectatorStartEnabled(for: cancelled, stage: stage))
        #expect(stage.scheduleEvents.count == count + 1)
        #expect(Set(stage.scheduleEvents.map(\.notificationID)).count == count + 1)
        let restart = try TestSeries(now: run.start.addingTimeInterval(60))
        #expect(restart.container !== run.container)
        #expect(restart.stage.scheduleEvents.count == count)
        #expect(restart.stage.scheduleEvents.allSatisfy { $0.status == "scheduled" })
        #expect(restart.stage.scheduleEvents.first { $0.notificationID == id }?.plannedStart == original.addingTimeInterval(60))
        #expect(cancelled.status == "officialCancelled")
        #expect(CarPlaySceneDelegate.statusLabel(cancelled) == "Отменено")
        #expect(!SchedulePresentation.events(stage).contains { $0 === cancelled })
        #expect(try restart.container.mainContext.fetchCount(FetchDescriptor<Stage>()) == 3)
    }

    @Test func startAlertPreservesSeconds() throws {
        let start = try #require(ISO8601DateFormatter().date(from: "2027-01-01T10:15:43Z"))
        let fields = NotificationManager.triggerComponents(for: start)
        #expect(Calendar.current.date(from: fields) == start)
    }

    @Test func crossesMidnight() throws {
        let utc = try #require(ISO8601DateFormatter().date(from: "2026-12-31T23:57:00Z"))
        let local = Calendar.current.startOfDay(for: utc).addingTimeInterval(-180)
        for anchor in [utc, local, local.addingTimeInterval(-180), local.addingTimeInterval(-1320)] {
            let run = try TestSeries(now: anchor)
            _ = try run.update(.add)
            let extra = try #require(run.stage.scheduleEvents.first { $0.notificationID == TestSeries.key(8) })
            #expect(extra.plannedStart == anchor.addingTimeInterval(1200))
            let night = try #require(run.stage.scheduleEvents.first { $0.notificationID == TestSeries.key(7) })
            let end = SchedulePresentation.end(night)
            #expect(!Calendar.current.isDate(night.plannedStart, inSameDayAs: end))
            #expect(run.stage.endDate >= end)
        }
    }
}
