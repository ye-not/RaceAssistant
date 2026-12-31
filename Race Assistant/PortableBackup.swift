import Foundation
import SwiftData
import CryptoKit

enum BackupError: LocalizedError {
    case damaged, version, missing, limit, active
    var errorDescription: String? {
        switch self {
        case .damaged: "Копия повреждена или содержит несовместимые записи."
        case .version: "Эта версия резервной копии не поддерживается."
        case .missing: "Хранилище не найдено. Не удаляйте приложение."
        case .limit: "Размер или число записей превышают лимит переноса."
        case .active: "Остановите GPS, завершите тестовый день и отключите CarPlay перед переносом данных."
        }
    }
}

struct BackupPreferences: Codable, Equatable {
    let spectator: Bool
    let seed: Int
    let catalog: Int
    let scheme: Bool
    let dakar: Bool
    let officialLinks, updates: Data?

    init(_ defaults: UserDefaults) {
        spectator = defaults.object(forKey: "spectatorRaceStartEnabled") as? Bool ?? true
        seed = defaults.integer(forKey: "RaceAssistantSeedImportVersion")
        catalog = defaults.integer(forKey: "raceassistant.circuitCatalog.version")
        scheme = defaults.bool(forKey: "raceassistant.mrw.gp9.seed.v1")
        officialLinks = defaults.data(forKey: OfficialContent.key)
        updates = defaults.data(forKey: "updates.v1")
        dakar = defaults.bool(forKey: DakarCalendar.key)
    }

    func apply(_ defaults: UserDefaults) {
        defaults.set(spectator, forKey: "spectatorRaceStartEnabled")
        defaults.set(seed, forKey: "RaceAssistantSeedImportVersion")
        defaults.set(catalog, forKey: "raceassistant.circuitCatalog.version")
        defaults.set(scheme, forKey: "raceassistant.mrw.gp9.seed.v1")
        defaults.set(officialLinks, forKey: OfficialContent.key)
        defaults.set(updates, forKey: "updates.v1")
        if defaults === UserDefaults.standard { OfficialContent.shared.reload() }
        defaults.set(dakar, forKey: DakarCalendar.key)
    }
}

/// Version 1 stores values and typed row references, never SQLite pages,
/// local file paths, device pairing state or executable archives.
struct PortableBackup: Codable {
    static let limit = 128 * 1024 * 1024
    private static let legacy = Data("RaceAssistant/1\n".utf8)
    private static let previous = Data("RaceAssistant/2\n".utf8)
    private static let third = Data("RaceAssistant/3\n".utf8)
    private static let fourth = Data("RaceAssistant/4\n".utf8)
    private static let fifth = Data("RaceAssistant/5\n".utf8)
    private static let sixth = Data("RaceAssistant/6\n".utf8)
    private static let magic = Data("RaceAssistant/7\n".utf8)
    var catalogExclusions: [LocalRemoval.CatalogExclusion]?
    var exclusions: [LocalRemoval.Exclusion]?
    var unavailableTrackCount: Int?
    var tracks: [String: Data]?
    var preferences: BackupPreferences
    var counts: [String: Int] = [:]
    var columns: [String: Data] = [:]

    func encoded() throws -> Data {
        let body = try PropertyListEncoder().encode(self)
        let data = Self.magic + Data(SHA256.hash(data: body)) + body
        guard data.count <= Self.limit else { throw BackupError.limit }
        return data
    }

    static func decode(_ data: Data) throws -> Self {
        guard data.count <= limit else { throw BackupError.limit }
        let v1 = data.starts(with: legacy)
        let v7 = data.starts(with: magic)
        let v6 = v7 || data.starts(with: sixth)
        let v5 = v6 || data.starts(with: fifth)
        let v4 = v5 || data.starts(with: fourth)
        let v3 = v4 || data.starts(with: third)
        guard v1 || v3 || data.starts(with: previous) else { throw BackupError.version }
        let bytes = data.dropFirst(magic.count)
        let body = bytes.dropFirst(32)
        guard Data(SHA256.hash(data: body)) == bytes.prefix(32),
              let copy = try? PropertyListDecoder().decode(Self.self, from: body),
              v7 ? copy.tracks != nil : (copy.tracks?.isEmpty ?? true),
              !v6 || ["localTrackID", "correctedMeters"].allSatisfy({ copy.columns["SafetyCarPeriod." + $0] != nil }),
              !v5 || ["Stage", "Championship", "Circuit"].allSatisfy({ copy.columns[$0 + ".contentID"] != nil }),
              copy.preferences.officialLinks.map({ (try? LinkFeed.decode($0)) != nil }) ?? true,
              copy.preferences.updates.map({ UpdateInbox.validCache($0) }) ?? true,
              (copy.columns["Stage.eventKindRaw"] != nil) == v4,
              (copy.columns["Stage.testingID"] != nil) == v4,
              (copy.columns["Stage.personalNote"] != nil) == v3,
              copy.counts.count == (v1 ? 15 : 16), (copy.counts["PersonalPlan"] == nil) == v1, copy.counts.values.allSatisfy({ (0...100_000).contains($0) }),
              copy.counts.values.reduce(0,+) <= 150_000,
              (0...5).contains(copy.preferences.seed), (0...16).contains(copy.preferences.catalog)
        else { throw BackupError.damaged }
        var result = copy
        if !v7 { result.tracks = nil }
        return result
    }

    func archivedTrack(_ id: UUID) throws -> MotionTrack {
        guard let data = tracks?[id.uuidString] else { throw BackupError.damaged }
        return try PropertyListDecoder().decode(TrackVault.Archive.self, from: data).validated(for: id)
    }

    @MainActor func verifiedFile() throws -> Data {
        let data = try encoded()
        let decoded = try Self.decode(data)
        let schema = AppModelContainer.schema
        let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let scratch = try ModelContainer(for: schema, configurations: [config])
        try decoded.populate(scratch.mainContext)
        for (key, _) in decoded.tracks ?? [:] {
            guard let id = UUID(uuidString: key) else { throw BackupError.damaged }
            _ = try decoded.archivedTrack(id)
        }
        return data
    }

    @MainActor static func capture(_ context: ModelContext, defaults: UserDefaults, vault suppliedVault: TrackVault? = nil, allowMissing: Bool = false) throws -> Self {
        let vault = suppliedVault ?? TrackVault.local
        guard !DeploymentGPS.shared.recording else { throw BackupError.active }
        try context.save()
        let graph = BackupGraph(context, source: nil, preferences: BackupPreferences(defaults))
        try graph.transfer()
        var backup = graph.copy
        var entries = [String: Data]()
        var missing = Set<UUID>()
        var remaining = limit
        for period in try context.fetch(FetchDescriptor<SafetyCarPeriod>()) {
            guard let id = period.localTrackID else { continue }
            guard try vault.available(id) else {
                guard allowMissing else { throw BackupError.missing }
                missing.insert(id)
                continue
            }
            let archive = try TrackVault.Archive(id: id, track: vault.read(id))
            let data = try PropertyListEncoder().encode(archive)
            guard data.count <= remaining else { throw BackupError.limit }
            remaining -= data.count
            entries[id.uuidString] = data
        }
        if !missing.isEmpty {
            let field = "SafetyCarPeriod.localTrackID"
            guard let column = backup.columns[field] else { throw BackupError.damaged }
            let ids = try PropertyListDecoder().decode([UUID?].self, from: column)
            backup.columns[field] = try PropertyListEncoder().encode(ids.map { id in
                id.flatMap { missing.contains($0) ? nil : $0 }
            })
            backup.unavailableTrackCount = missing.count
        }
        let removals = try RemovalJournal.exclusions(context)
        backup.catalogExclusions = removals.compactMap(\.catalogExclusion)
        backup.exclusions = removals.compactMap(\.exclusion)
        backup.tracks = entries
        return backup
    }

    @MainActor func populate(_ context: ModelContext) throws {
        context.autosaveEnabled = false
        defer { context.autosaveEnabled = true }
        let graph = BackupGraph(context, source: self, preferences: preferences)
        try graph.transfer()
        if let catalogExclusions {
            let keys = Set(catalogExclusions.map(\.key))
            guard catalogExclusions.count <= 100_000, keys.count == catalogExclusions.count,
                  keys.allSatisfy({ ScheduleIndex.Identity.key($0, "stage:") }) else { throw BackupError.damaged }
            for entry in catalogExclusions { context.insert(LocalRemoval(catalog: entry)) }
        }
        if let exclusions, !exclusions.isEmpty {
            guard exclusions.count <= 100_000, Set(exclusions.map(\.id)).count == exclusions.count else { throw BackupError.damaged }
            for entry in exclusions { context.insert(LocalRemoval(exclusion: entry)) }
        }
        try context.save()
        try graph.verify()
        if let tracks {
            let ids = try context.fetch(FetchDescriptor<SafetyCarPeriod>()).compactMap { $0.localTrackID?.uuidString }
            guard Set(ids) == Set(tracks.keys) else { throw BackupError.damaged }
        }
    }
}

/// A column is declared once for both directions. Inverse cascade collections
/// are reconstructed from their owning to-one links. Never match names.
@MainActor
private final class BackupGraph {
    let context: ModelContext
    let source: PortableBackup?
    var copy: PortableBackup
    var indexes = [PersistentIdentifier: Int]()
    var checks: [(ModelContext) throws -> Void] = []
    var fields = Set<String>()

    init(_ context: ModelContext, source: PortableBackup?, preferences: BackupPreferences) {
        self.context = context
        self.source = source
        copy = PortableBackup(preferences: preferences)
    }

    func table<T: PersistentModel>(_ make: @autoclosure () -> T) throws -> [T] {
        let key = String(describing: T.self)
        let existing = try context.fetch(FetchDescriptor<T>())
        if let source {
            guard existing.isEmpty, let count = source.counts[key], (0...100_000).contains(count)
            else { throw BackupError.damaged }
            let rows = (0..<count).map { _ in make() }
            for row in rows { context.insert(row) }
            return rows
        }
        copy.counts[key] = existing.count
        for (index, row) in existing.enumerated() { indexes[row.persistentModelID] = index }
        return existing
    }

    func column<T: PersistentModel, V: Codable & Equatable>(
        _ rows: [T], _ name: String, read: @escaping (T) throws -> V, write: (T,V) throws -> Void
    ) throws {
        let key = String(describing: T.self) + "." + name
        fields.insert(key)
        if let source {
            guard let bytes = source.columns[key],
                  let values = try? PropertyListDecoder().decode([V].self, from: bytes),
                  values.count == rows.count else { throw BackupError.damaged }
            for (row, value) in zip(rows, values) { try write(row, value) }
            checks.append { other in
                for (row, value) in zip(rows, values) {
                    guard let saved = other.model(for: row.persistentModelID) as? T,
                          try read(saved) == value else { throw BackupError.damaged }
                }
            }
        } else {
            copy.columns[key] = try PropertyListEncoder().encode(rows.map(read))
        }
    }

    func field<T: PersistentModel, V: Codable & Equatable>(_ rows: [T], _ name: String,
                                                           _ path: ReferenceWritableKeyPath<T,V>) throws {
        try column(rows, name, read: { $0[keyPath: path] }, write: { $0[keyPath: path] = $1 })
    }

    func index<T: PersistentModel>(_ value: T) throws -> Int {
        guard let i = indexes[value.persistentModelID] else { throw BackupError.damaged }
        return i
    }

    func link<T: PersistentModel, U: PersistentModel>(_ rows: [T], _ name: String,
        _ path: ReferenceWritableKeyPath<T,U?>, _ targets: [U]) throws {
        try column(rows, name, read: { [unowned self] in try $0[keyPath: path].map(self.index) }) { row, ref in
            row[keyPath: path] = try ref.map { i in
                guard targets.indices.contains(i) else { throw BackupError.damaged }
                return targets[i]
            }
        }
    }

    func many<T: PersistentModel, U: PersistentModel>(_ rows: [T], _ name: String,
        _ path: ReferenceWritableKeyPath<T,[U]>, _ targets: [U]) throws {
        try column(rows, name, read: { [unowned self] in try $0[keyPath: path].map(self.index).sorted() }) { row, refs in
            guard Set(refs).count == refs.count else { throw BackupError.damaged }
            row[keyPath: path] = try refs.map { i in
                guard targets.indices.contains(i) else { throw BackupError.damaged }
                return targets[i]
            }
        }
    }

    var verifyTables: [(ModelContext) throws -> Void] = []
    func register<T: PersistentModel>(_ rows: [T]) {
        verifyTables.append { [unowned self] other in
            guard try other.fetchCount(FetchDescriptor<T>()) == rows.count else { throw BackupError.damaged }
            for (index, row) in rows.enumerated() { self.indexes[row.persistentModelID] = index }
        }
    }

    func verify() throws {
        let other = ModelContext(context.container)
        for register in verifyTables { try register(other) }
        for check in checks { try check(other) }
    }

    func transfer() throws {
        let championshipRows = try table(Championship(name: ""))
        let seasonRows = try table(Season(year: 0))
        let stageRows = try table(Stage(name: "", startDate: .now, endDate: .now))
        let raceWeekendRows = try table(RaceWeekend(name: "", startDate: .now, endDate: .now))
        let scheduleEventRows = try table(ScheduleEvent(title: "", plannedStart: .now, plannedDuration: 0))
        let circuitRows = try table(Circuit(name: ""))
        let circuitConfigurationRows = try table(CircuitConfiguration(name: ""))
        let roleRows = try table(Role(name: ""))
        let raceClassRows = try table(RaceClass(name: ""))
        let eventRoleRows = try table(EventRole())
        let eventClassRows = try table(EventClass())
        let safetyCarPeriodRows = try table(SafetyCarPeriod())
        let raceInterruptionRows = try table(RaceInterruption(raceID: UUID(), flaggedAt: .now, originalPlannedStart: .now))
        let stewardIncidentRows = try table(StewardIncident(title: "", occurredAt: .now))
        let stewardIncidentTaskRows = try table(StewardIncidentTask(title: ""))

        if source == nil || source?.counts["PersonalPlan"] != nil {
            let plans = try table(PersonalPlan())
            register(plans)
            try field(plans, "planID", \.planID)
            try field(plans, "title", \.title)
            try field(plans, "start", \.start)
            try field(plans, "end", \.end)
            try field(plans, "place", \.place)
            try field(plans, "note", \.note)
            try field(plans, "remind", \.remind)
            try link(plans, "stage", \.stage, stageRows)
            try field(stageRows, "followsStage", \.followsStage)
            try field(stageRows, "pinnedToCalendar", \.pinnedToCalendar)
            try field(circuitRows, "followsCircuit", \.followsCircuit)
            guard plans.allSatisfy(\.valid), Set(plans.map(\.planID)).count == plans.count
            else { throw BackupError.damaged }
        } else {
            guard try context.fetchCount(FetchDescriptor<PersonalPlan>()) == 0 else { throw BackupError.damaged }
        }
        if source == nil || source?.columns["Stage.personalNote"] != nil {
            try field(stageRows, "personalNote", \.personalNote)
            try field(stageRows, "personalLinks", \.personalLinks)
            try field(seasonRows, "personalLinks", \.personalLinks)
            try field(championshipRows, "personalLinks", \.personalLinks)
        }
        if source == nil || source?.columns["Stage.eventKindRaw"] != nil {
            try field(stageRows, "eventKindRaw", \.eventKindRaw)
            try field(stageRows, "testingID", \.testingID)
        }
        register(championshipRows)
        try field(championshipRows, "name", \.name)
        if source == nil || source?.columns["Championship.contentID"] != nil { try field(championshipRows, "contentID", \.contentID) }
        try field(championshipRows, "logoData", \.logoData)
        try field(championshipRows, "isFollowed", \.isFollowed)
        try field(championshipRows, "website", \.website)
        try field(championshipRows, "organizer", \.organizer)
        try many(championshipRows, "raceClasses", \.raceClasses, raceClassRows)
        try field(championshipRows, "classesConfigured", \.classesConfigured)

        register(seasonRows)
        try field(seasonRows, "year", \.year)
        try field(seasonRows, "name", \.name)
        try field(seasonRows, "declaredStartYear", \.declaredStartYear)
        try field(seasonRows, "declaredEndYear", \.declaredEndYear)
        try link(seasonRows, "championship", \.championship, championshipRows)

        register(stageRows)
        try field(stageRows, "name", \.name)
        if source == nil || source?.columns["Stage.contentID"] != nil { try field(stageRows, "contentID", \.contentID) }
        try field(stageRows, "startDate", \.startDate)
        try field(stageRows, "endDate", \.endDate)
        try link(stageRows, "raceWeekend", \.raceWeekend, raceWeekendRows)
        try link(stageRows, "season", \.season, seasonRows)
        try link(stageRows, "circuit", \.circuit, circuitRows)
        try link(stageRows, "circuitConfiguration", \.circuitConfiguration, circuitConfigurationRows)
        try field(stageRows, "scheduleUpdatedAt", \.scheduleUpdatedAt)
        try field(stageRows, "officialSnapshot", \.officialSnapshot)
        try link(stageRows, "myRole", \.myRole, roleRows)
        try field(stageRows, "participationRawValue", \.participationRawValue)
        try many(stageRows, "participationClasses", \.participationClasses, raceClassRows)
        try many(stageRows, "raceClasses", \.raceClasses, raceClassRows)
        try field(stageRows, "classesConfigured", \.classesConfigured)
        try field(stageRows, "scheduleTimeZoneIdentifier", \.scheduleTimeZoneIdentifier)
        try field(stageRows, "notificationModeRawValue", \.notificationModeRawValue)
        try field(stageRows, "stageRemind10Minutes", \.stageRemind10Minutes)
        try field(stageRows, "stageRemind5Minutes", \.stageRemind5Minutes)
        try field(stageRows, "stageRemind1Minute", \.stageRemind1Minute)

        register(raceWeekendRows)
        try field(raceWeekendRows, "id", \.id)
        try field(raceWeekendRows, "name", \.name)
        try field(raceWeekendRows, "startDate", \.startDate)
        try field(raceWeekendRows, "endDate", \.endDate)
        try link(raceWeekendRows, "circuit", \.circuit, circuitRows)

        register(scheduleEventRows)
        try field(scheduleEventRows, "title", \.title)
        try field(scheduleEventRows, "plannedStart", \.plannedStart)
        try field(scheduleEventRows, "plannedDuration", \.plannedDuration)
        try field(scheduleEventRows, "actualStart", \.actualStart)
        try field(scheduleEventRows, "actualDuration", \.actualDuration)
        try field(scheduleEventRows, "status", \.status)
        try field(scheduleEventRows, "isRace", \.isRace)
        try field(scheduleEventRows, "groupID", \.groupID)
        try link(scheduleEventRows, "stage", \.stage, stageRows)
        try link(scheduleEventRows, "circuitConfiguration", \.circuitConfiguration, circuitConfigurationRows)
        try field(scheduleEventRows, "notificationID", \.notificationID)
        try field(scheduleEventRows, "officialSessionID", \.officialSessionID)
        try field(scheduleEventRows, "remind10Minutes", \.remind10Minutes)
        try field(scheduleEventRows, "remind5Minutes", \.remind5Minutes)
        try field(scheduleEventRows, "remind1Minute", \.remind1Minute)

        register(circuitRows)
        try field(circuitRows, "name", \.name)
        if source == nil || source?.columns["Circuit.contentID"] != nil { try field(circuitRows, "contentID", \.contentID) }
        try field(circuitRows, "shortName", \.shortName)
        try field(circuitRows, "city", \.city)
        try field(circuitRows, "country", \.country)
        try field(circuitRows, "lengthMeters", \.lengthMeters)
        try field(circuitRows, "website", \.website)
        try field(circuitRows, "circuitDescription", \.circuitDescription)
        try field(circuitRows, "latitude", \.latitude)
        try field(circuitRows, "longitude", \.longitude)
        try field(circuitRows, "coordinateNote", \.coordinateNote)
        try field(circuitRows, "sourceURL", \.sourceURL)
        try field(circuitRows, "logoData", \.logoData)
        try field(circuitRows, "defaultConfigurationID", \.defaultConfigurationID)

        register(circuitConfigurationRows)
        try field(circuitConfigurationRows, "configurationID", \.configurationID)
        try field(circuitConfigurationRows, "name", \.name)
        try field(circuitConfigurationRows, "lengthMeters", \.lengthMeters)
        try field(circuitConfigurationRows, "isArchived", \.isArchived)
        try field(circuitConfigurationRows, "schemeData", \.schemeData)
        try field(circuitConfigurationRows, "schemeMIMEType", \.schemeMIMEType)
        try link(circuitConfigurationRows, "circuit", \.circuit, circuitRows)

        register(roleRows)
        try field(roleRows, "name", \.name)
        try field(roleRows, "shortName", \.shortName)
        try field(roleRows, "active", \.active)

        register(raceClassRows)
        try field(raceClassRows, "name", \.name)
        try field(raceClassRows, "shortName", \.shortName)
        try field(raceClassRows, "active", \.active)

        register(eventRoleRows)
        try link(eventRoleRows, "scheduleEvent", \.scheduleEvent, scheduleEventRows)
        try link(eventRoleRows, "role", \.role, roleRows)

        register(eventClassRows)
        try link(eventClassRows, "scheduleEvent", \.scheduleEvent, scheduleEventRows)
        try link(eventClassRows, "raceClass", \.raceClass, raceClassRows)

        register(safetyCarPeriodRows)
        if source == nil || source?.columns["SafetyCarPeriod.localTrackID"] != nil {
            try field(safetyCarPeriodRows, "localTrackID", \.localTrackID)
            try field(safetyCarPeriodRows, "correctedMeters", \.correctedMeters)
            let ids = safetyCarPeriodRows.compactMap(\.localTrackID)
            guard Set(ids).count == ids.count,
                  safetyCarPeriodRows.compactMap(\.correctedMeters).allSatisfy({ $0.isFinite && $0 >= 0 })
            else { throw BackupError.damaged }
        }
        try field(safetyCarPeriodRows, "startedAt", \.startedAt)
        try field(safetyCarPeriodRows, "endedAt", \.endedAt)
        try field(safetyCarPeriodRows, "isRunning", \.isRunning)
        try field(safetyCarPeriodRows, "lapCount", \.lapCount)
        try field(safetyCarPeriodRows, "notes", \.notes)
        try link(safetyCarPeriodRows, "scheduleEvent", \.scheduleEvent, scheduleEventRows)
        try field(safetyCarPeriodRows, "circuitLengthMetersSnapshot", \.circuitLengthMetersSnapshot)
        try field(safetyCarPeriodRows, "configurationNameSnapshot", \.configurationNameSnapshot)

        register(raceInterruptionRows)
        try field(raceInterruptionRows, "raceID", \.raceID)
        try field(raceInterruptionRows, "flaggedAt", \.flaggedAt)
        try field(raceInterruptionRows, "originalPlannedStart", \.originalPlannedStart)
        try field(raceInterruptionRows, "outcomeRaw", \.outcomeRaw)
        try field(raceInterruptionRows, "fiveMinuteAt", \.fiveMinuteAt)
        try field(raceInterruptionRows, "continuationRaceID", \.continuationRaceID)
        try field(raceInterruptionRows, "plannedLaps", \.plannedLaps)
        try field(raceInterruptionRows, "completedLaps", \.completedLaps)
        try field(raceInterruptionRows, "continuationLaps", \.continuationLaps)

        register(stewardIncidentRows)
        try field(stewardIncidentRows, "incidentID", \.incidentID)
        try field(stewardIncidentRows, "createdAt", \.createdAt)
        try field(stewardIncidentRows, "occurredAt", \.occurredAt)
        try field(stewardIncidentRows, "title", \.title)
        try field(stewardIncidentRows, "incidentDescription", \.incidentDescription)
        try field(stewardIncidentRows, "driverNumbers", \.driverNumbers)
        try link(stewardIncidentRows, "raceClass", \.raceClass, raceClassRows)
        try link(stewardIncidentRows, "stage", \.stage, stageRows)
        try field(stewardIncidentRows, "verdict", \.verdict)
        try field(stewardIncidentRows, "outcomeRaw", \.outcomeRaw)
        try field(stewardIncidentRows, "reviewStartedAt", \.reviewStartedAt)
        try field(stewardIncidentRows, "decidedAt", \.decidedAt)

        register(stewardIncidentTaskRows)
        try field(stewardIncidentTaskRows, "taskID", \.taskID)
        try field(stewardIncidentTaskRows, "title", \.title)
        try field(stewardIncidentTaskRows, "kind", \.kind)
        try field(stewardIncidentTaskRows, "createdAt", \.createdAt)
        try field(stewardIncidentTaskRows, "dueAt", \.dueAt)
        try field(stewardIncidentTaskRows, "completedAt", \.completedAt)
        try link(stewardIncidentTaskRows, "incident", \.incident, stewardIncidentRows)
        if let source {
            guard fields == Set(source.columns.keys),
                  Set(raceWeekendRows.map(\.id)).count == raceWeekendRows.count,
                  Set(scheduleEventRows.map(\.notificationID)).count == scheduleEventRows.count,
                  Set(stewardIncidentRows.map(\.incidentID)).count == stewardIncidentRows.count,
                  Set(stewardIncidentTaskRows.map(\.taskID)).count == stewardIncidentTaskRows.count
            else { throw BackupError.damaged }
        }
    }
}
