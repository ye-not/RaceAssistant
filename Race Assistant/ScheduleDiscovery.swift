import Foundation
import SwiftData

struct ScheduleIndex: Decodable {
    struct Identity: Codable, Equatable {
        let seriesID, circuitID, stageID, season: String

        static func key(_ value: String, _ prefix: String) -> Bool {
            guard let id = UUID(uuidString: String(value.dropFirst(prefix.count))),
                  id.uuidString != "00000000-0000-0000-0000-000000000000" else { return false }
            return value == prefix + id.uuidString.lowercased()
        }

        var valid: Bool {
            Self.key(seriesID, "series:") && Self.key(circuitID, "circuit:") && Self.key(stageID, "stage:")
                && !season.isEmpty && season == season.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    struct Item: Decodable {
        enum State: String, Codable { case active, withdrawn, cancelled, suspended }
        let id, versionId: UUID
        let version: Int
        let state: State
        let identity: Identity?
    }

    let schemaVersion: Int
    let items: [Item]

    static func decode(_ data: Data) throws -> Self {
        let index = try JSONDecoder().decode(Self.self, from: data)
        let keys = index.items.compactMap { $0.identity?.stageID }
        guard index.schemaVersion == 2, Set(keys).count == keys.count,
              Set(index.items.map(\.id)).count == index.items.count,
              Set(index.items.map(\.versionId)).count == index.items.count,
              index.items.allSatisfy({ $0.state != .suspended && $0.version > 0 && $0.identity?.valid != false })
        else { throw OfficialSchedule.Failure.conflict }
        return index
    }

    // Older builds also minted link IDs from mutable display fields. Such an
    // ID alone is not evidence that the object came from the bundled import.
    // Compare canonical encoded IDs. A decoded identifier need not have the
    // same backing object as the live SwiftData identifier.
    static func token(_ id: PersistentIdentifier) -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(id))?.base64EncodedString()
    }

    @MainActor static func rememberSeed(_ objects: [any PersistentModel], defaults: UserDefaults) {
        let ids = objects.filter { $0 is Stage || $0 is Championship || $0 is Season || $0 is Circuit }
            .compactMap { token($0.persistentModelID) }
        guard !ids.isEmpty else { return }
        defaults.set(Array(evidence(defaults).union(ids)), forKey: "schedule.seed.ids")
        var dates = defaults.dictionary(forKey: "schedule.seed.dates") ?? [:]
        for case let stage as Stage in objects {
            if let key = token(stage.persistentModelID) {
                dates[key] = [stage.startDate, stage.endDate]
            }
        }
        defaults.set(dates, forKey: "schedule.seed.dates")
    }

    static func evidence(_ defaults: UserDefaults) -> Set<String> {
        Set(defaults.stringArray(forKey: "schedule.seed.ids") ?? [])
    }

    @MainActor static func trusted(_ stage: Stage) -> Bool {
        guard let id = stage.contentID else { return false }
        return ContentIndex.byID[id] == nil || evidence(.standard).contains(token(stage.persistentModelID) ?? "")
    }

    // Only IDs, never a title, date or fuzzy match. Repeat after any suspension.
    @MainActor
    struct Target {
        let stage: Stage?
        let season: Season
        let circuit: Circuit
    }

    @MainActor
    static func resolve(_ identity: Identity, context: ModelContext, index: ScheduleIndex? = nil, restoring: Bool = false) throws -> Target {
        func unique<T>(_ rows: [T]) throws -> T {
            guard rows.count == 1, let row = rows.first else { throw OfficialSchedule.Failure.conflict }
            return row
        }
        guard identity.valid else { throw OfficialSchedule.Failure.invalid }
        let series = try unique(context.fetch(FetchDescriptor<Championship>()).filter { $0.contentID == identity.seriesID })
        let season = try unique(series.seasons.filter { $0.displayName == identity.season })
        let circuit = try unique(context.fetch(FetchDescriptor<Circuit>()).filter { $0.contentID == identity.circuitID })
        let stages = try context.fetch(FetchDescriptor<Stage>())
        let matches = stages.filter { $0.contentID == identity.stageID }
        if matches.isEmpty {
            let seed = evidence(.standard)
            let imported = [series.persistentModelID, season.persistentModelID, circuit.persistentModelID]
                .allSatisfy { seed.contains(token($0) ?? "") }
            let corroborated = season.stages.contains { stage in
                guard stage.circuit === circuit, let data = stage.officialSnapshot,
                      let receipt = try? JSONDecoder().decode(OfficialSchedule.self, from: data),
                      let other = index?.items.first(where: { $0.id == receipt.id })?.identity else { return false }
                return other.stageID == stage.contentID && other.seriesID == identity.seriesID
                    && other.circuitID == identity.circuitID && other.season == identity.season
            }
            guard restoring || imported || corroborated else { throw OfficialSchedule.Failure.conflict }
            // An unkeyed legacy event could be this publication. Never duplicate it.
            guard !season.stages.contains(where: { $0.contentID == nil && ($0.circuit == nil || $0.circuit === circuit) })
            else { throw OfficialSchedule.Failure.conflict }
            return Target(stage: nil, season: season, circuit: circuit)
        }
        let stage = try unique(matches)
        guard stage.season === season, stage.circuit === circuit, !stage.isTesting else {
            throw OfficialSchedule.Failure.conflict
        }
        return Target(stage: stage, season: season, circuit: circuit)
    }
}
