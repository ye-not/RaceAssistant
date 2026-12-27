import Foundation
import SwiftData

/// RA-CONTENT-001-R2 routes.json, source 18. Calendar only, no circuit or start times.
@MainActor
enum DakarCalendar {
    static let key = "raceassistant.dakar.2027"
    static func install(_ context: ModelContext, defaults: UserDefaults = .standard) throws {
        guard !defaults.bool(forKey: key), !context.hasChanges else { return }
        let name = "Dakar Rally"
        let existing = try context.fetch(FetchDescriptor<Championship>())
        let stages = try context.fetch(FetchDescriptor<Stage>())
        // Do not repurpose a locally maintained series or silently duplicate it.
        guard !existing.contains(where: { matches($0.name) }),
              !stages.contains(where: { matches($0.name) && $0.season?.year == 2027 }) else { return }
        let calendar = Calendar(identifier: .gregorian)
        guard let start = calendar.date(from: DateComponents(year: 2027, month: 1, day: 9)),
              let end = calendar.date(from: DateComponents(year: 2027, month: 1, day: 23))
        else { throw CocoaError(.fileReadCorruptFile) }
        let series = Championship(name: name)
        series.website = "https://www.dakar.com/en/overall-route"
        let season = Season(year: 2027, championship: series)
        let stage = Stage(name: "Dakar Rally 2027", startDate: start, endDate: end, season: season)
        context.insert(series)
        context.insert(season)
        context.insert(stage)
        do { try context.save() } catch { context.rollback(); throw error }
        defaults.set(true, forKey: key)
    }

    private static func matches(_ name: String) -> Bool {
        name.localizedCaseInsensitiveContains("Dakar") || name.localizedCaseInsensitiveContains("Дакар")
    }
}
