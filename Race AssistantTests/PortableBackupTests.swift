import Foundation
import SwiftData
import Testing
@testable import Race_Assistant

@MainActor
struct PortableBackupTests {
    private func isolated(_ test: (URL, UserDefaults, ModelContainer) throws -> Void) throws {
        let id = UUID().uuidString
        let root = URL.temporaryDirectory.appendingPathComponent(id)
        let defaults = try #require(UserDefaults(suiteName: id))
        defer {
            defaults.removePersistentDomain(forName: id)
            try? FileManager.default.removeItem(at: root)
        }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        let schema = AppModelContainer.schema
        let store = try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)])
        try test(root, defaults, store)
    }

    @Test func personalAndProfessionalRecordsOnCleanInstall() throws {
        try isolated { root, defaults, store in
            let context = store.mainContext
            let series = Championship(name: "Local")
            series.isFollowed = true
            series.website = "https://example.org"
            let season = Season(year: 2027, championship: series)
            let circuit = Circuit(name: "Track")
            let config = CircuitConfiguration(name: "Short", lengthMeters: 1234, circuit: circuit)
            config.schemeData = Data(repeating: 3, count: 1_500_000)
            circuit.defaultConfiguration = config
            let role = Role(name: "SC")
            let group = RaceClass(name: "GT")
            let stage = Stage(name: "Custom", startDate: .now, endDate: .now, season: season,
                              circuit: circuit, myRole: role, notificationMode: .myRole, stageRemind1Minute: true)
            stage.participationClasses = [group]
            stage.circuitConfiguration = config
            stage.raceWeekend = RaceWeekend(name: "Weekend", startDate: .now, endDate: .now)
            let race = ScheduleEvent(title: "Edited", plannedStart: .now, plannedDuration: 20, stage: stage, isRace: true)
            race.actualStart = Date(timeIntervalSince1970: 1_800_000_123)
            race.actualDuration = 22
            race.status = "finished"
            context.insert(race)
            context.insert(EventRole(scheduleEvent: race, role: role))
            context.insert(EventClass(scheduleEvent: race, raceClass: group))
            context.insert(SafetyCarPeriod(lapCount: 2, notes: "Local note", scheduleEvent: race))
            context.insert(RaceInterruption(raceID: race.notificationID, flaggedAt: .now, originalPlannedStart: race.plannedStart))
            let incident = StewardIncident(title: "Decision", occurredAt: .now, stage: stage)
            incident.raceClass = group
            let task = StewardIncidentTask(title: "Closed", incident: incident)
            task.completedAt = .now
            context.insert(task)
            let travel = PersonalPlan(title: "Arrival", start: stage.startDate.addingTimeInterval(-172800))
            stage.personalNote = "Synthetic note"
            stage.personalLinks = "https://example.org/stage"
            season.personalLinks = "https://example.org/season"
            series.personalLinks = "https://example.org/series"
            travel.stage = stage
            travel.note = "Synthetic"
            travel.remind = true
            stage.followsStage = true
            circuit.followsCircuit = true
            context.insert(travel)
            defaults.set(false, forKey: "spectatorRaceStartEnabled")
            let archive = try PortableBackup.capture(context, defaults: defaults).verifiedFile()
            defaults.set(true, forKey: "spectatorRaceStartEnabled")
            @MainActor func clean() throws -> ModelContainer {
                let schema = AppModelContainer.schema
                return try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)])
            }
            let target = AppStores(root: root, defaults: defaults, original: clean)
            try target.replace(with: archive)
            #expect(!defaults.bool(forKey: "spectatorRaceStartEnabled"))
            try target.replace(with: archive)
            try target.replace(with: nil)
            let restart = AppStores(root: root, defaults: defaults, original: clean)
            let restored = try restart.live.get().mainContext
            let events = try restored.fetch(FetchDescriptor<ScheduleEvent>())
            #expect(events.count == 1)
            let result = try #require(events.first)
            let savedPlans = try restored.fetch(FetchDescriptor<PersonalPlan>())
            #expect(savedPlans.count == 1)
            let plan = try #require(savedPlans.first)
            #expect(plan.planID == travel.planID && plan.start == travel.start && plan.remind)
            #expect(plan.stage?.personalNote == stage.personalNote && plan.stage?.personalLinks == stage.personalLinks)
            #expect(plan.stage?.season?.personalLinks == season.personalLinks)
            #expect(plan.stage?.season?.championship?.personalLinks == series.personalLinks)
            #expect(plan.stage === result.stage && plan.note == travel.note)
            #expect(plan.stage?.followsStage == true && plan.stage?.circuit?.followsCircuit == true)
            #expect(result.title == "Edited" && result.status == "finished")
            #expect(result.actualStart == race.actualStart && result.actualDuration == 22)
            #expect(result.notificationID == race.notificationID)
            #expect(result.safetyCarPeriods.first?.notes == "Local note")
            #expect(result.stage?.myRole === result.eventRoles.first?.role)
            #expect(result.stage?.participationClasses.first === result.eventClasses.first?.raceClass)
            #expect(result.stage?.stewardIncidents.first?.tasks.first?.completedAt != nil)
            #expect(result.stage?.raceWeekend?.name == "Weekend")
            #expect(result.effectiveConfiguration?.schemeData == config.schemeData)
            #expect(result.stage?.season?.championship?.website == series.website)
            #expect(result.stage?.season?.championship?.isFollowed == true)
            #expect(result.stage?.stageRemind1Minute == true)
            #expect(try restored.fetch(FetchDescriptor<RaceInterruption>()).first?.raceID == race.notificationID)
            try FileManager.default.removeItem(at: root.appendingPathComponent("restore.plist"))
            let missing = AppStores(root: root, defaults: defaults, original: clean)
            #expect(throws: Error.self) { try missing.live.get() }
        }
    }

    @Test func undoRestoresOriginalDiskAndPreferences() throws {
        try isolated { root, defaults, replacement in
            let schema = AppModelContainer.schema
            let filename = ModelConfiguration(schema: schema).url.lastPathComponent
            let transition = StoreTransition(source: root.appendingPathComponent(filename), defaults: defaults, domain: "test")
            @MainActor func original() throws -> ModelContainer {
                try transition.open { url in
                    let config = ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none)
                    return try ModelContainer(for: schema, configurations: [config])
                }
            }
            defaults.set(false, forKey: "spectatorRaceStartEnabled")
            replacement.mainContext.insert(Championship(name: "New"))
            let file = try PortableBackup.capture(replacement.mainContext, defaults: defaults).verifiedFile()
            defaults.set(true, forKey: "spectatorRaceStartEnabled")
            let stores = AppStores(root: root, defaults: defaults, original: original)
            try stores.live.get().mainContext.insert(Championship(name: "Before"))
            try stores.replace(with: file)
            #expect(try stores.live.get().mainContext.fetch(FetchDescriptor<Championship>()).first?.name == "New")
            #expect(!defaults.bool(forKey: "spectatorRaceStartEnabled"))
            try stores.replace(with: nil)
            #expect(try stores.live.get().mainContext.fetch(FetchDescriptor<Championship>()).first?.name == "Before")
            #expect(defaults.bool(forKey: "spectatorRaceStartEnabled"))
        }
    }

    @Test func malformedAndInterruptedReplacementPreserveCurrent() throws {
        try isolated { root, defaults, store in
            let context = store.mainContext
            context.insert(Championship(name: "Keep me"))
            var copy = try PortableBackup.capture(context, defaults: defaults)
            let file = try copy.verifiedFile()
            let target = AppStores(root: root, defaults: defaults) { store }
            var incompatible = file
            incompatible[0] = 0
            #expect(throws: Error.self) { try target.replace(with: incompatible) }
            #expect(throws: Error.self) { try target.replace(with: file.dropLast()) }
            copy.columns.removeValue(forKey: "Championship.name")
            #expect(throws: Error.self) { try target.replace(with: copy.encoded()) }
            #expect(throws: Error.self) { try target.replace(with: file) { throw BackupError.damaged } }
            #expect(try target.live.get() === store)
            #expect(try context.fetch(FetchDescriptor<Championship>()).first?.name == "Keep me")
            #expect(!target.canUndo)
            #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
        }
    }

    @Test func dakarAcrossThreeWeeksAndRepeatedLaunch() throws {
        try isolated { _, defaults, store in
            let context = store.mainContext
            try DakarCalendar.install(context, defaults: defaults)
            try DakarCalendar.install(context, defaults: defaults)
            let stages = try context.fetch(FetchDescriptor<Stage>())
            #expect(stages.count == 1)
            let stage = try #require(stages.first)
            #expect(stage.circuit == nil && stage.scheduleEvents.isEmpty)
            for day in [9, 15, 23] {
                let date = try #require(Calendar.current.date(from: DateComponents(year: 2027, month: 1, day: day)))
                #expect(UpcomingStagesView.overlaps(stage, week: date))
                #expect(SchedulePresentation.todayStages(stages, now: date).count == 1)
            }
        }
    }

    @Test func fullCatalogTransfer() throws {
        try isolated { root, defaults, store in
            let context = store.mainContext
            DefaultReferenceData.seedIfNeeded(modelContext: context)
            SeedDataImporter.importIfNeeded(modelContext: context, defaults: defaults)
            CircuitCatalogSetup.apply(context, defaults: defaults)
            try DakarCalendar.install(context, defaults: defaults)
            let backup = try PortableBackup.capture(context, defaults: defaults)
            #expect(backup.counts["Stage"] == 314)
            let file = try backup.verifiedFile()
            let target = AppStores(root: root, defaults: defaults) { store }
            try target.replace(with: file)
            let dest = try target.live.get().mainContext
            #expect(try dest.fetchCount(FetchDescriptor<Stage>()) == 314)
            #expect(try dest.fetchCount(FetchDescriptor<ScheduleEvent>()) == backup.counts["ScheduleEvent"])
        }
    }
}

extension PortableBackupTests {
    @Test func restoredCancellationKeepsBaselineAndHistory() throws {
        try isolated { _, defaults, store in
            let context = store.mainContext
            let stage = Stage(name: "Round", startDate: .now, endDate: .now)
            context.insert(stage)
            try context.save()
            let id = UUID()
            let a = OfficialSchedule.Row(id: UUID(), title: "A", start: "09:00:00", end: "09:10:00", next_day: false, minutes: 10)
            let b = OfficialSchedule.Row(id: UUID(), title: "B", start: "10:00:00", end: "10:10:00", next_day: false, minutes: 10)
            func value(_ version: Int, _ rows: [OfficialSchedule.Row]) -> OfficialSchedule {
                OfficialSchedule(schemaVersion: 2, version: version, id: id, versionId: UUID(),
                    series: "Series", stage: "Round", day: "2027-01-03", zone: "UTC", rows: rows)
            }
            try value(1, [a, b]).apply(to: stage, context: context)
            try value(2, [b]).apply(to: stage, context: context)
            let file = try PortableBackup.capture(context, defaults: defaults).verifiedFile()
            let schema = AppModelContainer.schema
            let copy = try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)])
            try PortableBackup.decode(file).populate(copy.mainContext)
            let round = try #require(copy.mainContext.fetch(FetchDescriptor<Stage>()).first)
            #expect(round.officialSnapshot == stage.officialSnapshot)
            #expect(ScheduleReceipt.read(round.officialSnapshot)?.changes.first?.id == a.id)
            try copy.mainContext.save()
            try value(3, [a, b]).apply(to: round, context: copy.mainContext)
            #expect(round.scheduleEvents.count == 2 && round.scheduleEvents.allSatisfy { $0.status == "scheduled" })
        }
    }
}

extension PortableBackupTests {
    @Test func cleanupSurvivesTwoStoreSwitches() throws {
        try isolated { root, defaults, replacement in
            let schema = AppModelContainer.schema
            let filename = ModelConfiguration(schema: schema).url.lastPathComponent
            let transition = StoreTransition(source: root.appendingPathComponent(filename), defaults: defaults, domain: "test")
            @MainActor func original() throws -> ModelContainer {
                try transition.open { url in
                    let config = ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none)
                    return try ModelContainer(for: schema, configurations: [config])
                }
            }
            let file = try PortableBackup.capture(replacement.mainContext, defaults: defaults).verifiedFile()
            let stores = AppStores(root: root, defaults: defaults, original: original)
            let originalStore = try stores.live.get()
            defer { withExtendedLifetime(originalStore) {} }
            let first = originalStore.mainContext
            let orphan = UUID(), linked = UUID(), active = UUID()
            RemovalJournal.enqueue([orphan, linked, active], in: first)
            let copy = try PortableBackup.capture(first, defaults: defaults).verifiedFile()
            try PortableBackup.decode(copy).populate(replacement.mainContext)
            #expect(try replacement.mainContext.fetchCount(FetchDescriptor<LocalRemoval>()) == 0)
            let period = SafetyCarPeriod(startedAt: .now)
            period.localTrackID = linked
            first.insert(period)
            try first.save()
            let vault = TrackVault(root: root.appending(path: "LocalTracks"))
            var removed = Set<UUID>()
            try stores.replace(with: file)
            let second = try stores.live.get().mainContext
            #expect(try second.fetchCount(FetchDescriptor<LocalRemoval>()) == 0)
            let failed = RemovalJournal.retry(second, vault: vault, stores: stores) { _ in throw BackupError.missing }
            #expect(!failed)
            try stores.replace(with: file)
            let restarted = AppStores(root: root, defaults: defaults, original: original)
            let current = try restarted.live.get().mainContext
            let live = SafetyCarPeriod(startedAt: .now)
            live.localTrackID = active
            current.insert(live)
            try current.save()
            let complete = RemovalJournal.retry(current, vault: vault, stores: restarted) { removed.insert($0) }
            #expect(!complete && removed == [orphan])
            let check = try original()
            #expect(try check.mainContext.fetchCount(FetchDescriptor<LocalRemoval>()) == 2)
        }
    }
}
