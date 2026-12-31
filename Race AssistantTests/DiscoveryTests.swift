import Foundation
import SwiftData
import Testing
@testable import Race_Assistant

@MainActor
struct DiscoveryTests {
    private let identity = ScheduleIndex.Identity(seriesID: "series:70194439-d40c-4e1a-bbfa-a083f465a865",
        circuitID: "circuit:37b35f0b-ec54-4cb3-aa20-fd02576db602",
        stageID: "stage:00000000-0000-0000-0000-000000000065", season: "2027")

    private func fixture() throws -> (ModelContainer, Season, Circuit) {
        let config = ModelConfiguration(isStoredInMemoryOnly: true)
        let store = try ModelContainer(for: AppModelContainer.schema, configurations: [config])
        let series = Championship(name: "Local title")
        series.contentID = identity.seriesID
        let season = Season(year: 2027, championship: series)
        let circuit = Circuit(name: "Local circuit")
        circuit.contentID = identity.circuitID
        store.mainContext.insert(season)
        store.mainContext.insert(circuit)
        try store.mainContext.save()
        return (store, season, circuit)
    }

    @Test func stableKeysOnly() throws {
        let (store, season, circuit) = try fixture()
        let context = store.mainContext
        let stage = Stage(name: "Round", startDate: .now, endDate: .now, season: season, circuit: circuit)
        context.insert(stage)
        try context.save()
        #expect(throws: Error.self) { try ScheduleIndex.resolve(identity, context: context) }
        stage.contentID = identity.stageID
        stage.name = "Renamed"
        try context.save()
        #expect(try ScheduleIndex.resolve(identity, context: context).stage === stage)
        let copy = Circuit(name: "Duplicate")
        copy.contentID = identity.circuitID
        context.insert(copy)
        try context.save()
        #expect(throws: Error.self) { try ScheduleIndex.resolve(identity, context: context) }
        context.delete(copy)
        let duplicate = Season(year: 2027, championship: season.championship)
        context.insert(duplicate)
        try context.save()
        #expect(throws: Error.self) { try ScheduleIndex.resolve(identity, context: context) }
    }

    @Test func legacyLinkIsNotSeedEvidence() throws {
        let (store, season, circuit) = try fixture()
        season.championship?.name = "СМП РСКГ"
        season.name = "2026"
        let date = try #require(Calendar.current.date(from: DateComponents(year: 2026, month: 5, day: 15)))
        let stage = Stage(name: "Спринт 1", startDate: date, endDate: date, season: season, circuit: circuit)
        store.mainContext.insert(stage)
        try store.mainContext.save()
        try ContentIndex.bind(store.mainContext)
        #expect(stage.contentID != nil)
        #expect(!ScheduleIndex.trusted(stage))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["RA_DISCOVERY_TEST"] != nil))
    func djangoDiscovery() async throws {
        let url = try #require(URL(string: "http://127.0.0.1:18521"))
        let (store, season, circuit) = try fixture()
        let context = store.mainContext
        let sync = ScheduleSync()
        let previousDates = UserDefaults.standard.dictionary(forKey: "schedule.seed.dates")
        defer { UserDefaults.standard.set(previousDates, forKey: "schedule.seed.dates") }
        let previousEvidence = UserDefaults.standard.stringArray(forKey: "schedule.seed.ids")
        defer { UserDefaults.standard.set(previousEvidence, forKey: "schedule.seed.ids") }
        #expect(throws: Error.self) { try ScheduleIndex.resolve(identity, context: context) }
        let championship = try #require(season.championship)
        ScheduleIndex.rememberSeed([season, championship, circuit], defaults: .standard)
        _ = try ScheduleIndex.resolve(identity, context: context)
        let offline = try #require(URL(string: "http://127.0.0.1:18522"))
        await sync.discover(context, base: offline)
        #expect(season.stages.isEmpty && sync.discoveryMessage != nil)
        await sync.discover(context, base: url)
        let stage = try #require(season.stages.first)
        let event = try #require(stage.scheduleEvents.first)
        #expect(stage.contentID == identity.stageID && !stage.followsStage && !stage.pinnedToCalendar)
        #expect(stage.circuit === circuit && stage.myRole == nil && !stage.isInterested)
        let snapshot = stage.officialSnapshot
        stage.personalNote = "Keep"
        stage.personalLinks = "https://example.org"
        stage.followsStage = true
        event.actualStart = event.plannedStart
        let sc = SafetyCarPeriod(startedAt: .now, endedAt: .now, lapCount: 3, scheduleEvent: event)
        context.insert(sc)
        try context.save()
        await sync.discover(context, base: url)
        #expect(stage.officialSnapshot == snapshot && season.stages.count == 1)
        await sync.discover(context, base: offline)
        #expect(stage.officialSnapshot == snapshot && stage.personalNote == "Keep")
        let (second, other, track) = try fixture()
        let existing = Stage(name: "Custom", startDate: .now, endDate: .now, season: other, circuit: track)
        existing.contentID = identity.stageID
        second.mainContext.insert(existing)
        try second.mainContext.save()
        await sync.discover(second.mainContext, base: url)
        #expect(existing.officialSnapshot == nil && other.stages.count == 1 && existing.name == "Custom")
        let userDate = existing.startDate
        #expect(sync.suggestions[existing.persistentModelID] != nil)
        let bytes = try #require(Data(base64Encoded: ProcessInfo.processInfo.environment["RA_DISCOVERY_FIRST"] ?? ""))
        let old = try JSONDecoder().decode(OfficialSchedule.self, from: bytes)
        let revised = try #require(try await sync.confirm(old, stage: existing, context: second.mainContext, base: url))
        #expect(revised.version > old.version && existing.officialSnapshot == nil)
        let accepted = try await sync.confirm(revised, stage: existing, context: second.mainContext, base: url)
        #expect(accepted == nil && existing.startDate == userDate && existing.name == "Custom")
        let (third, before, venue) = try fixture()
        let previous = Stage(name: old.stage, startDate: .now, endDate: .now, season: before, circuit: venue)
        previous.contentID = identity.stageID
        previous.personalNote = "Private"
        third.mainContext.insert(previous)
        try third.mainContext.save()
        try old.apply(to: previous, context: third.mainContext)
        let original = try #require(previous.scheduleEvents.first)
        original.actualStart = original.plannedStart
        let history = SafetyCarPeriod(startedAt: .now, endedAt: .now, lapCount: 2, scheduleEvent: original)
        third.mainContext.insert(history)
        try third.mainContext.save()
        await sync.discover(third.mainContext, base: url)
        let (manual, fourth, lane) = try fixture()
        let mapped = Stage(name: old.stage, startDate: .now, endDate: .now, season: fourth, circuit: lane)
        manual.mainContext.insert(mapped)
        try manual.mainContext.save()
        try old.apply(to: mapped, context: manual.mainContext)
        await sync.refresh(mapped, context: manual.mainContext, manual: true, base: url)
        #expect(mapped.name == previous.name && mapped.startDate == previous.startDate)
        #expect(mapped.scheduleEvents.first?.plannedDuration == original.plannedDuration)
        #expect(ScheduleReceipt.read(mapped.officialSnapshot)?.changes.count == ScheduleReceipt.read(previous.officialSnapshot)?.changes.count)
        #expect(previous.name == "Moved" && previous.personalNote == "Private")
        #expect(previous.scheduleEvents.count == 1 && previous.scheduleEvents.first === original)
        #expect(original.safetyCarPeriods.first === history && original.actualStart != original.plannedStart)
        let (raw, _) = try await URLSession.shared.data(from: url.appending(path: "v2/schedules"))
        let index = try ScheduleIndex.decode(raw)
        for item in index.items where item.state != .active {
            let legacy = Stage(name: "Legacy", startDate: .now, endDate: .now)
            legacy.personalNote = "Keep"
            third.mainContext.insert(legacy)
            try third.mainContext.save()
            let prior = OfficialSchedule(schemaVersion: 2, version: 1, id: item.id, versionId: item.versionId,
                series: old.series, stage: old.stage, day: old.day, zone: old.zone, rows: old.rows)
            try prior.apply(to: legacy, context: third.mainContext)
            let saved = legacy.scheduleEvents.first
            await sync.discover(third.mainContext, base: url)
            #expect(legacy.scheduleEvents.first === saved && legacy.publicationState == item.state && legacy.personalNote == "Keep")
            let reason: OfficialSchedule.Failure = item.state == .withdrawn ? .withdrawn : .cancelled
            #expect(sync.status[legacy.persistentModelID] == ScheduleSync.message(reason))
        }
        #expect(index.items.count == 3)
        _ = try RemovalJournal.delete([existing], in: second.mainContext)
        await sync.discover(second.mainContext, base: url)
        #expect(try second.mainContext.fetchCount(FetchDescriptor<Stage>()) == 0)
        let bytesAfterDeletion = try PortableBackup.capture(second.mainContext, defaults: .standard).verifiedFile()
        let clean = try ModelContainer(for: AppModelContainer.schema, configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
        try PortableBackup.decode(bytesAfterDeletion).populate(clean.mainContext)
        #expect(try RemovalJournal.exclusions(clean.mainContext).first?.publicationID == old.id)
        await sync.discover(clean.mainContext, base: url, restoring: old.id)
        #expect(try clean.mainContext.fetchCount(FetchDescriptor<Stage>()) == 1)
        #expect(try RemovalJournal.exclusions(clean.mainContext).isEmpty)
        #expect(event.actualStart != nil && event.safetyCarPeriods.first === sc && stage.followsStage)
    }
}
