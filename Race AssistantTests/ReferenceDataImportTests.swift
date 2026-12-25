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

extension ReferenceDataImportTests {
    private func sample(_ version: Int, _ rows: [OfficialSchedule.Row]) -> OfficialSchedule {
        OfficialSchedule(schemaVersion: 2, version: version,
                         id: UUID(uuidString: "11111111-1111-4111-8111-111111111111")!,
                         versionId: UUID(), series: "Series", stage: "Round", day: "2027-01-03", zone: "UTC", rows: rows)
    }

    @Test func stableRowsAndRollback() throws {
        let store = try container()
        let context = store.mainContext
        let stage = try fixture(context)
        let personal = ScheduleEvent(title: "Private", plannedStart: .now, plannedDuration: 5, stage: stage)
        context.insert(personal)
        try context.save()
        let first = OfficialSchedule.Row(id: UUID(), title: "Race", start: "08:00:00", end: "08:15:00", next_day: false, minutes: 15)
        let second = OfficialSchedule.Row(id: UUID(), title: "Race", start: "08:00:00", end: "08:15:00", next_day: false, minutes: 15)
        let v1 = sample(1, [first, second])
        try v1.apply(to: stage, context: context)
        let repeated = try v1.apply(to: stage, context: context)
        #expect(!repeated)
        #expect(stage.scheduleEvents.count == 3)
        let race = try #require(stage.scheduleEvents.first { $0.officialSessionID == first.id })
        let removed = try #require(stage.scheduleEvents.first { $0.officialSessionID == second.id })
        let id = race.notificationID
        race.actualDuration = 10
        let period = SafetyCarPeriod(startedAt: .now, lapCount: 2, notes: "", scheduleEvent: race)
        context.insert(period)
        try context.save()
        let revised = OfficialSchedule.Row(id: first.id, title: "Final", start: "23:55:00", end: "00:20:00", next_day: true, minutes: 25)
        let v3 = sample(3, [revised])
        #expect(throws: Error.self) {
            try v3.apply(to: stage, context: context) { throw OfficialSchedule.Failure.unavailable }
        }
        #expect(race.title == "Race")
        #expect(removed.status == "scheduled")
        try v3.apply(to: stage, context: context)
        #expect(race.title == "Final" && race.plannedDuration == 25)
        #expect(race.notificationID == id && race.actualDuration == 10)
        #expect(period.scheduleEvent === race && personal.stage === stage)
        #expect(removed.status == "officialCancelled")
        #expect(throws: Error.self) { try v1.apply(to: stage, context: context) }
        race.title = "My edit"
        try context.save()
        #expect(throws: Error.self) { try sample(4, [first]).apply(to: stage, context: context) }
        #expect(race.title == "My edit")
        #expect(throws: Error.self) { try sample(5, [first, first]).validated() }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["RA_LOCAL_V2"] == "1"))
    func localServerAndPreviousStore() async throws {
        let original = URL.documentsDirectory.appendingPathComponent("Synthetic7659")
        let fm = FileManager.default
        let copy = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: copy) }
        try fm.copyItem(at: original, to: copy)
        let url = copy.appendingPathComponent("old.store")
        let originalFile = original.appendingPathComponent("old.store")
        let bytes = try Data(contentsOf: originalFile)
        // Simulate an interrupted copy. The old store must remain recoverable.
        try Data("invalid sqlite".utf8).write(to: url, options: .atomic)
        #expect(throws: Error.self) { try container(at: url) }
        try fm.removeItem(at: copy)
        try fm.copyItem(at: original, to: copy)
        #expect(try Data(contentsOf: url) == bytes)
        let store = try container(at: url)
        let context = store.mainContext
        let stage = try #require(context.fetch(FetchDescriptor<Stage>()).first)
        let period = try #require(context.fetch(FetchDescriptor<SafetyCarPeriod>()).first)
        let personal = try #require(stage.scheduleEvents.first)
        #expect(personal.actualDuration == 19 && period.scheduleEvent === personal)
        let endpoint = URL(string: "http://127.0.0.1:58405")!
        let scheduleID = sample(1, []).id
        var baseline: OfficialSchedule?
        var localID: UUID?
        if let source = ProcessInfo.processInfo.environment["RA_LOCAL_BASELINE"], let v1 = UUID(uuidString: source) {
            let row = OfficialSchedule.Row(id: UUID(uuidString: "22222222-2222-4222-8222-222222222222")!,
                title: "Race", start: "08:00:00", end: "08:15:00", next_day: false, minutes: 15)
            let first = OfficialSchedule(schemaVersion: 2, version: 1, id: scheduleID, versionId: v1,
                series: "Series", stage: "Round", day: "2027-01-03", zone: "UTC", rows: [row])
            try first.apply(to: stage, context: context)
            localID = try #require(stage.scheduleEvents.first { $0.officialSessionID == row.id }).notificationID
            baseline = first
        }
        let value = try await OfficialSchedule.fetch(from: endpoint, id: scheduleID, previous: baseline)
        try value.apply(to: stage, context: context)
        if let localID {
            let updated = try #require(stage.scheduleEvents.first { $0.notificationID == localID })
            #expect(updated.title == "Race revised")
            #expect(value.rows.first?.start == "09:00:00")
        }
        let repeatValue = try await OfficialSchedule.fetch(from: endpoint, id: value.id, previous: value)
        let changed = try repeatValue.apply(to: stage, context: context)
        #expect(!changed)
        #expect(stage.scheduleEvents.count == value.rows.count + 1)
        #expect(period.lapCount == 3 && period.scheduleEvent === personal)
        #expect(personal.notificationID.uuidString == "00112233-4455-6677-8899-AABBCCDDEEFF")
        #expect(try Data(contentsOf: originalFile) == bytes)
    }
}

extension ReferenceDataImportTests {
    @Test func rejectIncompleteAndInconsistentUpdates() throws {
        let row = OfficialSchedule.Row(id: UUID(), title: "Test", start: "08:00:00", end: "08:15:00", next_day: false, minutes: 15)
        let another = OfficialSchedule.Row(id: UUID(), title: "Other", start: "08:00:00", end: "08:15:00", next_day: false, minutes: 15)
        let old = sample(1, [row, another])
        let data = try JSONEncoder().encode(sample(2, [row]))
        #expect(throws: Error.self) { try OfficialSchedule.decode(data, id: old.id, previous: old) }
        var body = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        body["changed"] = true
        body["changes"] = ["added": [], "changed": [], "cancelled": []] as [String: [String]]
        let malformed = try JSONSerialization.data(withJSONObject: body)
        #expect(throws: Error.self) { try OfficialSchedule.decode(malformed, id: old.id, previous: old) }
    }
}

private final class OfflineScheduleProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
    }
    override func stopLoading() {}
}

extension ReferenceDataImportTests {
    @Test func networkFailureRetainsLastSnapshot() async throws {
        let store = try container()
        let context = store.mainContext
        let stage = try fixture(context)
        let row = OfficialSchedule.Row(id: UUID(), title: "Test", start: "08:00:00", end: "08:15:00", next_day: false, minutes: 15)
        let old = sample(1, [row])
        try old.apply(to: stage, context: context)
        let saved = stage.officialSnapshot
        let event = try #require(stage.scheduleEvents.first)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [OfflineScheduleProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        do {
            let update = try await OfficialSchedule.fetch(from: URL(string: "https://example.invalid")!,
                                                          id: old.id, previous: old, session: session)
            try update.apply(to: stage, context: context)
            Issue.record("Expected an offline error")
        } catch let error as URLError {
            #expect(error.code == .notConnectedToInternet)
        }
        #expect(stage.officialSnapshot == saved)
        #expect(stage.scheduleEvents.count == 1)
        #expect(stage.scheduleEvents.first === event)
        #expect(!context.hasChanges)
    }
}
