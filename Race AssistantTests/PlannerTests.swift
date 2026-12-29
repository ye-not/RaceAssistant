import UserNotifications
import Foundation
import CryptoKit
import SwiftData
import Testing
@testable import Race_Assistant

@MainActor
struct PlannerTests {
    private func memory() throws -> ModelContainer {
        let schema = AppModelContainer.schema
        return try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)])
    }

    @Test func personalEntriesSurviveRestoreAndStageDeletion() throws {
        let store = try memory()
        let context = store.mainContext
        let now = Calendar.current.startOfDay(for: Date())
        let stage = Stage(name: "Fixture", startDate: now, endDate: now)
        stage.circuit = Circuit(name: "Track")
        stage.circuit?.followsCircuit = true
        stage.followsStage = true
        #expect(!stage.inPlanner)
        stage.pinnedToCalendar = true
        #expect(stage.inPlanner && !stage.isInterested)
        let item = PersonalPlan(title: "Arrival", start: now.addingTimeInterval(-3600))
        item.end = now
        #expect(!item.covers(now))
        item.end = now.addingTimeInterval(60)
        #expect(item.covers(now))
        item.remind = true
        item.note = "Synthetic"
        item.place = "A"
        item.stage = stage
        context.insert(stage)
        context.insert(item)
        let id = item.planID
        let request = NotificationManager.planRequest(item, now: now.addingTimeInterval(-7200))
        #expect(request?.identifier == item.reminderID)
        #expect(NotificationManager.planRequest(item, now: now) == nil)
        let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
        let file = try PortableBackup.capture(context, defaults: defaults).verifiedFile()
        let target = try memory()
        try PortableBackup.decode(file).populate(target.mainContext)
        let copy = try #require(target.mainContext.fetch(FetchDescriptor<PersonalPlan>()).first)
        #expect(copy.planID == id && copy.note == "Synthetic" && copy.place == "A" && copy.remind)
        let linked = try #require(copy.stage)
        #expect(linked.followsStage && linked.pinnedToCalendar && linked.circuit?.followsCircuit == true)
        target.mainContext.delete(linked)
        try target.mainContext.save()
        let reopened = ModelContext(target)
        let orphan = try #require(reopened.fetch(FetchDescriptor<PersonalPlan>()).first)
        #expect(orphan.stage == nil && orphan.planID == id)
        reopened.delete(orphan)
        try reopened.save()
        #expect(try reopened.fetchCount(FetchDescriptor<PersonalPlan>()) == 0)
    }

    @Test func versionOneBackup() throws {
        let old = try memory()
        let stage = Stage(name: "Legacy", startDate: .now, endDate: .now)
        stage.participation = .official
        old.mainContext.insert(stage)
        let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
        var graph = try PortableBackup.capture(old.mainContext, defaults: defaults)
        graph.columns = graph.columns.filter { !$0.key.hasSuffix(".personalLinks") && !["Stage.personalNote", "Stage.eventKindRaw", "Stage.testingID"].contains($0.key) }
        let v2Body = try PropertyListEncoder().encode(graph)
        let v2File = Data("RaceAssistant/2\n".utf8) + Data(SHA256.hash(data: v2Body)) + v2Body
        let v2 = try memory()
        try PortableBackup.decode(v2File).populate(v2.mainContext)
        let prior = try #require(v2.mainContext.fetch(FetchDescriptor<Stage>()).first)
        #expect(prior.personalNote.isEmpty && prior.personalLinks.isEmpty && prior.participation == .official)
        graph.counts.removeValue(forKey: "PersonalPlan")
        graph.columns = graph.columns.filter { !$0.key.hasPrefix("PersonalPlan.") &&
            !["Stage.followsStage","Stage.pinnedToCalendar","Circuit.followsCircuit"].contains($0.key) }
        let body = try PropertyListEncoder().encode(graph)
        let file = Data("RaceAssistant/1\n".utf8) + Data(SHA256.hash(data: body)) + body
        let dest = try memory()
        try PortableBackup.decode(file).populate(dest.mainContext)
        let restored = try #require(dest.mainContext.fetch(FetchDescriptor<Stage>()).first)
        #expect(restored.participation == .official && !restored.pinnedToCalendar && !restored.followsStage)
        #expect(try dest.mainContext.fetchCount(FetchDescriptor<PersonalPlan>()) == 0)
    }
}

extension PlannerTests {
    @Test func periodsAndDuplicateIDs() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.firstWeekday = 2
        let date = try #require(calendar.date(from: DateComponents(year: 2027, month: 1, day: 1)))
        let week = PlannerGrid.dates(date, month: false, calendar: calendar)
        #expect(week.count == 7 && calendar.component(.year, from: week[0]) == 2026)
        let month = PlannerGrid.dates(date, month: true, calendar: calendar)
        #expect(month.filter { calendar.component(.month, from: $0) == 1 }.count == 31)
        #expect(Set(month).count == month.count && month.count % 7 == 0)
        let store = try memory()
        let a = PersonalPlan(title: "A")
        let b = PersonalPlan(title: "B")
        b.planID = a.planID
        store.mainContext.insert(a)
        store.mainContext.insert(b)
        let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
        #expect(throws: BackupError.self) { try PortableBackup.capture(store.mainContext, defaults: defaults) }
    }
}
