import Foundation
import SwiftData
import Testing
@testable import Race_Assistant

@MainActor
struct ReferenceDataImportTests {
    private func container(at url: URL? = nil) throws -> ModelContainer {
        let schema = Schema([Championship.self, Season.self, Stage.self, RaceWeekend.self,
            ScheduleEvent.self, Circuit.self, CircuitConfiguration.self, Role.self, RaceClass.self,
            EventRole.self, EventClass.self, SafetyCarPeriod.self, RaceInterruption.self,
            StewardIncident.self, StewardIncidentTask.self])
        let config = url.map { ModelConfiguration(schema: schema, url: $0, cloudKitDatabase: .none) }
            ?? ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        return try ModelContainer(for: schema, configurations: [config])
    }

    @Test func freshSeedAndRepeatedInitialization() throws {
        let key = "RaceAssistantSeedImportVersion"
        let original = UserDefaults.standard.integer(forKey: key)
        let suite = "SeedTests-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let url = directory.appendingPathComponent("test.store")
        // Compare serialized identities across independent store coordinators.
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        var circuits = Set<Data>()
        var links = [Data: Data]()
        var configurationID: UUID?
        for pass in 1...3 {
            let store = try container(at: url)
            let context = store.mainContext
            #expect(defaults.integer(forKey: key) == (pass == 1 ? 0 : 4))
            DefaultReferenceData.seedIfNeeded(modelContext: context)
            SeedDataImporter.importIfNeeded(modelContext: context, defaults: defaults)
            SeedDataImporter.repairBundledStageLinks(modelContext: context)
            SeedDataImporter.fillEmptyBundledSchedules(modelContext: context)
            if pass == 1 {
                let custom = Circuit(name: "Synthetic")
                context.insert(custom)
                let config = CircuitConfiguration(name: "Route", lengthMeters: 1500, circuit: custom)
                context.insert(config)
                try context.save()
                configurationID = config.configurationID
            }
            let tracks = try context.fetch(FetchDescriptor<Circuit>())
            let stages = try context.fetch(FetchDescriptor<Stage>())
            let ids = Set(try tracks.map { try encoder.encode($0.persistentModelID) })
            let currentLinks = Dictionary(uniqueKeysWithValues: try stages.compactMap { stage in
                try stage.circuit.map { (try encoder.encode(stage.persistentModelID), try encoder.encode($0.persistentModelID)) }
            })
            let aliases = tracks.map(\.name).filter { ["KazanRing", "NRing"].contains($0) }
            let rec = stages.filter { $0.season?.championship?.name == "REC" && $0.name == "4h" }
                .sorted { $0.startDate < $1.startDate }
            print("Seed pass \(pass): circuits \(tracks.count), aliases \(aliases), stages \(stages.count), REC \(rec.count)")
            #expect(tracks.count == 35)
            #expect(aliases.isEmpty)
            #expect(tracks.filter { ["KazanRing Canyon", "NRing Circuit"].contains($0.name) }.count == 2)
            #expect(tracks.first { $0.name == "Synthetic" }?.configurations.first?.configurationID == configurationID)
            #expect(stages.count == 58)
            #expect(currentLinks.count == stages.count)
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd"
            #expect(rec.map { formatter.string(from: $0.startDate) } == ["2026-05-30", "2026-06-27", "2026-07-10", "2026-08-01"])
            #expect(rec.compactMap { $0.circuit?.name } == ["Moscow Raceway", "Moscow Raceway", "Igora Drive", "Moscow Raceway"])
            if pass == 1 {
                circuits = ids
                links = currentLinks
            } else {
                #expect(circuits == ids)
                #expect(links == currentLinks)
            }
            #expect(defaults.integer(forKey: key) == 4)
            #expect(UserDefaults.standard.integer(forKey: key) == original)
        }
    }

    private func fixture(_ context: ModelContext) throws -> Stage {
        let series = Championship(name: "Synthetic")
        let season = Season(year: 2026, championship: series)
        let stage = Stage(name: "Test", startDate: .now, endDate: .now, season: season)
        context.insert(series)
        context.insert(season)
        context.insert(stage)
        stage.scheduleTimeZoneIdentifier = "UTC"
        try context.save()
        return stage
    }

    private func reload(_ context: ModelContext, _ stage: Stage, data: Data? = nil) throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: url) }
        let json = try data ?? SeedDataImporter.exportCurrentJSON(modelContext: context, stage: stage)
        try json.write(to: url)
        _ = try SeedDataImporter.importExternalJSON(from: url, modelContext: context, expectedStage: stage, updateReminders: false)
    }

    @Test func noRepairOfAmbiguousOrDeletedSeedStages() throws {
        let suite = "ExistingSeed-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = try container()
        let context = store.mainContext
        let series = Championship(name: "REC")
        let season = Season(year: 2026, championship: series)
        let custom = Date(timeIntervalSince1970: 1_800_000_000)
        let stage = Stage(name: "4h", startDate: custom, endDate: custom, season: season)
        context.insert(series)
        context.insert(season)
        context.insert(stage)
        try context.save()
        SeedDataImporter.importIfNeeded(modelContext: context, defaults: defaults)
        SeedDataImporter.repairBundledStageLinks(modelContext: context)
        #expect(season.stages.filter { $0.name == "4h" }.count == 1)
        #expect(stage.startDate == custom)
        #expect(stage.circuit == nil)
        context.delete(stage)
        try context.save()
        SeedDataImporter.importIfNeeded(modelContext: context, defaults: defaults)
        SeedDataImporter.fillEmptyBundledSchedules(modelContext: context)
        #expect(!season.stages.contains { $0.name == "4h" })
    }

    @Test func ambiguousScheduleIsRejectedBeforeReplacement() throws {
        let store = try container()
        let context = store.mainContext
        let stage = try fixture(context)
        let event = ScheduleEvent(title: "Keep", plannedStart: .now, plannedDuration: 10, stage: stage)
        context.insert(event)
        try context.save()
        let data = try SeedDataImporter.exportCurrentJSON(modelContext: context, stage: stage)
        let series = try #require(stage.season?.championship)
        let other = Season(name: "Other", declaredStartYear: 2026, championship: series)
        context.insert(other)
        let duplicate = Stage(name: stage.name, startDate: .now, endDate: .now, season: other)
        context.insert(duplicate)
        try context.save()
        #expect(throws: Error.self) { try reload(context, stage, data: data) }
        #expect(stage.scheduleEvents.first === event)
        #expect(duplicate.scheduleEvents.isEmpty)
        duplicate.season = stage.season
        other.year = 2027
        try context.save()
        #expect(throws: Error.self) { try reload(context, stage, data: data) }
        #expect(stage.scheduleEvents.first === event)
        #expect(duplicate.scheduleEvents.isEmpty)
    }

    @Test func ordinaryFactsAndProfessionalRecordsSurvive() throws {
        let store = try container()
        let context = store.mainContext
        let stage = try fixture(context)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let event = ScheduleEvent(title: "Practice", plannedStart: start, plannedDuration: 20, stage: stage)
        event.actualStart = start.addingTimeInterval(30)
        event.actualDuration = 19
        event.status = "finished"
        let id = event.notificationID
        let race = ScheduleEvent(title: "Race", plannedStart: start.addingTimeInterval(3600), plannedDuration: 60, stage: stage, isRace: true)
        let period = SafetyCarPeriod(startedAt: race.plannedStart, lapCount: 3, notes: "Synthetic", scheduleEvent: race)
        period.circuitLengthMetersSnapshot = 2300
        let incident = StewardIncident(title: "Test", occurredAt: start, stage: stage)
        incident.verdict = "Review"
        let task = StewardIncidentTask(title: "Check", incident: incident)
        task.dueAt = start
        context.insert(event)
        context.insert(race)
        context.insert(period)
        context.insert(incident)
        context.insert(task)
        try context.save()
        try reload(context, stage)
        let saved = try #require(stage.scheduleEvents.first { $0.title == "Practice" })
        #expect(saved.notificationID == id)
        #expect(saved.status == "finished")
        #expect(saved.actualStart == start.addingTimeInterval(30))
        #expect(saved.actualDuration == 19)
        let read = ModelContext(store)
        let sc = try #require(read.fetch(FetchDescriptor<SafetyCarPeriod>()).first)
        #expect(sc.lapCount == 3 && sc.circuitLengthMetersSnapshot == 2300)
        #expect(sc.scheduleEvent?.title == "Race")
        let savedTask = try #require(read.fetch(FetchDescriptor<StewardIncidentTask>()).first)
        #expect(savedTask.dueAt == start)
        #expect(savedTask.incident?.verdict == "Review")
        #expect(savedTask.incident?.stage?.persistentModelID == stage.persistentModelID)
    }

    @Test func midnightRoundTrip() throws {
        let store = try container()
        let context = store.mainContext
        let stage = try fixture(context)
        let start = try #require(ISO8601DateFormatter().date(from: "2026-12-31T23:30:00Z"))
        context.insert(ScheduleEvent(title: "Night", plannedStart: start, plannedDuration: 90, stage: stage))
        try context.save()
        try reload(context, stage)
        let saved = try #require(stage.scheduleEvents.first)
        #expect(saved.plannedStart == start)
        #expect(saved.plannedDuration == 90)
    }

    @Test func legacyOvernightAndContradictoryEnd() throws {
        let store = try container()
        let context = store.mainContext
        let stage = try fixture(context)
        let start = try #require(ISO8601DateFormatter().date(from: "2026-03-28T22:30:00Z"))
        stage.scheduleTimeZoneIdentifier = "Europe/Berlin"
        context.insert(ScheduleEvent(title: "Night", plannedStart: start, plannedDuration: 210, stage: stage))
        try context.save()
        let bytes = try SeedDataImporter.exportCurrentJSON(modelContext: context, stage: stage)
        var object = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        var schedules = try #require(object["scheduleImports"] as? [[String: Any]])
        var events = try #require(schedules[0]["events"] as? [[String: Any]])
        #expect(events[0]["endTime"] is NSNull)
        // 23:30 CET + 210 minutes is 04:00 CEST on the next day.
        events[0]["endTime"] = "04:00"
        schedules[0]["events"] = events
        object["scheduleImports"] = schedules
        try reload(context, stage, data: JSONSerialization.data(withJSONObject: object))
        let event = try #require(stage.scheduleEvents.first)
        #expect(event.plannedDuration == 210)
        let id = event.notificationID
        events[0]["endTime"] = "05:00"
        schedules[0]["events"] = events
        object["scheduleImports"] = schedules
        let invalid = try JSONSerialization.data(withJSONObject: object)
        #expect(throws: Error.self) { try reload(context, stage, data: invalid) }
        let stored = try ModelContext(store).fetch(FetchDescriptor<ScheduleEvent>())
        #expect(stored.count == 1)
        #expect(stored.first?.notificationID == id)
        #expect(stored.first?.plannedDuration == 210)
    }

    @Test func missingFactMatchDoesNotDeleteLocalData() throws {
        let store = try container()
        let context = store.mainContext
        let stage = try fixture(context)
        let data = try SeedDataImporter.exportCurrentJSON(modelContext: context, stage: stage)
        let event = ScheduleEvent(title: "Manual", plannedStart: .now, plannedDuration: 10, stage: stage)
        event.actualDuration = 8
        context.insert(event)
        try context.save()
        #expect(throws: Error.self) { try reload(context, stage, data: data) }
        #expect(stage.scheduleEvents.first === event)
        #expect(event.actualDuration == 8)
    }
}

extension ReferenceDataImportTests {
    @Test func duplicateSeriesCannotBeSelectedByFetchOrder() throws {
        let store = try container()
        let context = store.mainContext
        let first = try fixture(context)
        let event = ScheduleEvent(title: "Keep", plannedStart: .now, plannedDuration: 10, stage: first)
        context.insert(event)
        try context.save()
        let data = try SeedDataImporter.exportCurrentJSON(modelContext: context, stage: first)
        let second = try fixture(context)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: url) }
        try data.write(to: url)
        #expect(throws: Error.self) {
            _ = try SeedDataImporter.importExternalJSON(from: url, modelContext: context, updateReminders: false)
        }
        #expect(first.scheduleEvents.first === event)
        #expect(second.scheduleEvents.isEmpty)
    }

    @Test func shiftedRaceWithFactsAndSCIsNotReassigned() throws {
        let store = try container()
        let context = store.mainContext
        let stage = try fixture(context)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let race = ScheduleEvent(title: "Race", plannedStart: start, plannedDuration: 60, stage: stage, isRace: true)
        context.insert(race)
        try context.save()
        let data = try SeedDataImporter.exportCurrentJSON(modelContext: context, stage: stage)
        race.plannedStart = start.addingTimeInterval(600)
        race.actualDuration = 53
        let id = race.notificationID
        let period = SafetyCarPeriod(startedAt: race.plannedStart, lapCount: 2, notes: "", scheduleEvent: race)
        context.insert(period)
        try context.save()
        #expect(throws: Error.self) { try reload(context, stage, data: data) }
        #expect(period.scheduleEvent === race)
        #expect(race.notificationID == id)
        #expect(race.actualDuration == 53)
        race.actualDuration = nil
        try context.save()
        try reload(context, stage, data: data)
        #expect(period.scheduleEvent?.notificationID == id)
        #expect(period.scheduleEvent?.plannedStart == start)
    }

    @Test func failedSeedLeavesNoPartialWrites() throws {
        let store = try container()
        let context = store.mainContext
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        for _ in 0..<2 { context.insert(Championship(name: "REC")) }
        try context.save()
        SeedDataImporter.importIfNeeded(modelContext: context, defaults: defaults)
        #expect(!context.hasChanges)
        #expect(try context.fetchCount(FetchDescriptor<Championship>()) == 2)
        #expect(try context.fetchCount(FetchDescriptor<Stage>()) == 0)
        #expect(defaults.integer(forKey: "RaceAssistantSeedImportVersion") == 0)
    }
}

extension ReferenceDataImportTests {
    @Test func lateScheduleAmbiguityRollsBackAllSeedChanges() throws {
        let store = try container()
        let context = store.mainContext
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let series = Championship(name: "СМП РСКГ")
        let season = Season(year: 2026, championship: series)
        context.insert(series)
        context.insert(season)
        for _ in 0..<2 {
            context.insert(Stage(name: "Спринт 5", startDate: .now, endDate: .now, season: season))
        }
        try context.save()
        SeedDataImporter.importIfNeeded(modelContext: context, defaults: defaults)
        #expect(!context.hasChanges)
        #expect(try context.fetchCount(FetchDescriptor<Championship>()) == 1)
        #expect(try context.fetchCount(FetchDescriptor<Stage>()) == 2)
        #expect(try context.fetchCount(FetchDescriptor<Circuit>()) == 0)
        #expect(defaults.integer(forKey: "RaceAssistantSeedImportVersion") == 0)
    }
}
