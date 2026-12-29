import CryptoKit
import Foundation
import SwiftData
import Testing
@testable import Race_Assistant

@MainActor struct OfficialTestTests {
    private func memory() throws -> ModelContainer {
        let schema = AppModelContainer.schema
        return try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)])
    }

    @Test func testingDoesNotReassignRaceClassesOnRestart() throws {
        let store = try memory()
        let context = store.mainContext
        let series = Championship(name: "Series")
        let season = Season(year: 2027, championship: series)
        let race = Stage(name: "Race", startDate: .now, endDate: .now, season: season)
        let test = Stage(name: "Test", startDate: .now, endDate: .now, season: season)
        test.eventKind = .test
        let category = RaceClass(name: "GT")
        series.raceClasses = [category]
        race.raceClasses = [category]
        race.classesConfigured = true
        context.insert(race)
        context.insert(test)
        try context.save()
        StageClassSetup.configure(context)
        StageClassSetup.configure(context)
        let reopened = ModelContext(store)
        let stages = try reopened.fetch(FetchDescriptor<Stage>())
        let original = try #require(stages.first { !$0.isTesting })
        let other = try #require(stages.first { $0.isTesting })
        #expect(original.raceClasses.map(\.name) == ["GT"])
        #expect(other.raceClasses.isEmpty && other.availableClasses.map(\.name) == ["GT"])
    }

    @Test func calendarAndCorrection() throws {
        let store = try memory()
        let context = store.mainContext
        let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
        DefaultReferenceData.seedIfNeeded(modelContext: context)
        SeedDataImporter.importIfNeeded(modelContext: context, defaults: defaults)
        CircuitCatalogSetup.apply(context, defaults: defaults)
        try DakarCalendar.install(context, defaults: defaults)
        let before = try context.fetch(FetchDescriptor<Stage>())
        let roar = try #require(before.first { $0.name == "Roar Before The Rolex 24" })
        roar.personalNote = "Note"
        roar.pinnedToCalendar = true
        try context.save()
        try TestingCalendar.install(context, defaults: defaults)
        try TestingCalendar.install(context, defaults: defaults)
        try TestingCalendar.install(context, defaults: #require(UserDefaults(suiteName: UUID().uuidString)))
        let all = try context.fetch(FetchDescriptor<Stage>())
        let tests = all.filter(EventScope.tests.includes)
        #expect(all.count == 327)
        #expect(all.filter(EventScope.races.includes).count == 310)
        #expect(all.filter(EventScope.all.includes).count == all.count)
        #expect(Set(tests.compactMap(\.testingID)) == Set(TestingCalendar.entries.map(\.id)))
        #expect(tests.flatMap(\.scheduleEvents).count == 30)
        #expect(tests.allSatisfy { $0.myRole == nil && $0.scheduleEvents.allSatisfy { !$0.isRace && $0.safetyCarPeriods.isEmpty } })
        #expect(roar.inPlanner && roar.isTesting && roar.personalNote == "Note")
        #expect(roar.season?.championshipRounds.contains(roar) == false)
        #expect(roar.scheduleEvents.count == 6)
        #expect(roar.scheduleTimeZoneIdentifier == "America/New_York")
        let bahrain = try #require(tests.first { $0.testingID == "bahrain" })
        #expect(bahrain.scheduleEvents.isEmpty)
        let series = try #require(bahrain.season?.championship)
        let item = ExplorerItem(series, now: bahrain.startDate)
        let term = ExplorerSearch.key("Bahrain Pre-Season")
        #expect(item.matchingEvents(term, scope: .tests, upcomingOnly: false).first === bahrain)
        #expect(item.matchingEvents(term, scope: .races, upcomingOnly: false).isEmpty)
        #expect(Grandstand.covers(bahrain, day: bahrain.endDate))
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let data = try SeedDataImporter.exportCurrentJSON(modelContext: context, stage: roar)
        var json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var imports = try #require(json["scheduleImports"] as? [[String: Any]])
        #expect(imports[0]["eventKind"] as? String == "test")
        var rows = try #require(imports[0]["events"] as? [[String: Any]])
        rows[0]["title"] = "Correction"
        imports[0]["events"] = rows
        for kind in ["test", nil] {
            imports[0]["eventKind"] = kind
            json["scheduleImports"] = imports
            try JSONSerialization.data(withJSONObject: json).write(to: file)
            _ = try SeedDataImporter.importExternalJSON(from: file, modelContext: context, expectedStage: roar, updateReminders: false)
            #expect(roar.scheduleEvents.count == 6 && roar.scheduleEvents.contains { $0.title == "Correction" })
            #expect(roar.personalNote == "Note" && roar.isTesting)
        }
        let backup = try PortableBackup.capture(context, defaults: defaults)
        let target = try memory()
        try PortableBackup.decode(backup.verifiedFile()).populate(target.mainContext)
        let restored = try target.mainContext.fetch(FetchDescriptor<Stage>())
        #expect(restored.filter(\.isTesting).count == 17)
        #expect(restored.first { $0.testingID == "roar" }?.personalNote == "Note")
    }

    @Test func preserveExistingProgrammeAndDeletion() throws {
        let store = try memory()
        let context = store.mainContext
        let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
        let entry = try #require(TestingCalendar.entries.first { $0.id == "roar" })
        let series = Championship(name: entry.series)
        let season = Season(year: 2027, championship: series)
        let track = Circuit(name: entry.circuit)
        let calendar = Calendar(identifier: .gregorian)
        let start = try #require(calendar.date(from: DateComponents(year: 2027, month: 1, day: 22)))
        let end = try #require(calendar.date(byAdding: .day, value: 2, to: start))
        let stage = Stage(name: entry.title, startDate: start, endDate: end, season: season, circuit: track)
        let own = ScheduleEvent(title: "Private", plannedStart: start, plannedDuration: 20, stage: stage)
        stage.personalNote = "My note"
        context.insert(own)
        try context.save()
        try TestingCalendar.install(context, defaults: defaults)
        #expect(stage.isTesting && stage.scheduleEvents.count == 1)
        #expect(stage.scheduleEvents.first === own && stage.personalNote == "My note")
        // The same circuit also hosts the December IMSA pre-season test.
        let other = try #require(season.stages.first { $0.testingID == "dis" })
        context.delete(stage)
        try context.save()
        try TestingCalendar.install(context, defaults: defaults)
        let remaining = try context.fetch(FetchDescriptor<Stage>())
        #expect(remaining.count == 1 && remaining.first === other)
        #expect(!remaining.contains { $0.testingID == "roar" })
    }

    @Test func previousBackup() throws {
        let store = try memory()
        store.mainContext.insert(Stage(name: "Legacy", startDate: .now, endDate: .now))
        let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
        var graph = try PortableBackup.capture(store.mainContext, defaults: defaults)
        graph.columns.removeValue(forKey: "Stage.testingID")
        graph.columns.removeValue(forKey: "Stage.eventKindRaw")
        let body = try PropertyListEncoder().encode(graph)
        let file = Data("RaceAssistant/3\n".utf8) + Data(SHA256.hash(data: body)) + body
        let target = try memory()
        try PortableBackup.decode(file).populate(target.mainContext)
        let stage = try #require(target.mainContext.fetch(FetchDescriptor<Stage>()).first)
        #expect(stage.name == "Legacy" && stage.eventKind == .race)
    }
}
