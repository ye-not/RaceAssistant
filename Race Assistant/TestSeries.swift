import SwiftData
import UIKit
import UserNotifications

@MainActor
@Observable final class TestSeries {
    enum Change: String, CaseIterable {
        case move = "Перенести гонку GT на 3 минуты"
        case cancel = "Отменить гонку Touring"
        case add = "Добавить общий заезд на +20 мин"
    }

    private struct Resource: Decodable {
        let series: [Series]
        let scheduleImports: [Round]
        struct Series: Decodable { let logoAsset: String }
        struct Round: Decodable {
            let stageName: String
            let configuration: String?
            let events: [SeedScheduleEvent]
            let scenario: Scenario?
        }
        struct Scenario: Decodable {
            let offsetMinutesBySourceRow: [String: Int]
            let fixedLocalTimeRow: Int
            let updates: [Edit]
        }
        struct Edit: Decodable {
            let moveRow, cancelRow, offsetMinutes: Int?
            let addRow: SeedScheduleEvent?
        }
    }

    let container: ModelContainer
    let stages: [Stage]
    let stage: Stage
    let start: Date
    private let source: Resource.Round
    private let scenario: Resource.Scenario
    private let publicationID = UUID()
    private(set) var changes: Set<Change> = []

    static func key(_ row: Int) -> UUID {
        UUID(uuid: (0x52, 0x41, 0x54, 0x53, 0x91, 0xf3, 0x4d, 0x27,
                    0xa2, 0x73, 0x51, 0x12, 0xd4, 0x89, 0x03, UInt8(row)))
    }

    static func clearOrphanedAlerts() {
        guard AppStores.current.demo == nil else { return }
        for row in 1...8 { NotificationManager.shared.removeNotifications(id: key(row)) }
    }

    init(now: Date) throws {
        guard let url = Bundle.main.url(forResource: "RATS", withExtension: "json"),
              let svg = Bundle.main.url(forResource: "MRW_GP9", withExtension: "svg")
        else { throw OfficialSchedule.Failure.unavailable }
        let bytes = try Data(contentsOf: url)
        let resource = try JSONDecoder().decode(Resource.self, from: bytes)
        let schema = AppModelContainer.schema
        container = try ModelContainer(for: schema, configurations: [
            ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        ])
        try SeedDataImporter.testCalendar(bytes, in: container)
        let context = container.mainContext
        let rounds = try context.fetch(FetchDescriptor<Stage>(sortBy: [SortDescriptor(\.startDate)]))
        guard rounds.count == 3, let round = resource.scheduleImports.first(where: { $0.scenario != nil }),
              let scenario = round.scenario, let config = round.configuration,
              rounds[1].name == round.stageName, let track = rounds[1].circuit,
              let championship = rounds[1].season?.championship,
              let asset = resource.series.first?.logoAsset, let logo = UIImage(named: asset)?.pngData()
        else { throw OfficialSchedule.Failure.invalid }
        self.scenario = scenario
        source = round
        stages = rounds
        stage = rounds[1]
        championship.logoData = logo
        let layout = CircuitConfiguration(name: config, lengthMeters: track.lengthMeters, circuit: track)
        context.insert(layout)
        layout.schemeData = try Data(contentsOf: svg)
        layout.schemeMIMEType = "image/svg+xml"
        track.defaultConfiguration = layout
        stage.circuitConfiguration = layout
        let calendar = Calendar.current
        let anchor = Date(timeIntervalSince1970: ceil(now.timeIntervalSince1970))
        start = anchor
        for (index, item) in rounds.enumerated() {
            guard let date = calendar.date(byAdding: .day, value: (index - 1) * 7, to: anchor)
            else { throw OfficialSchedule.Failure.invalid }
            let shift = calendar.startOfDay(for: date).timeIntervalSince(item.startDate)
            item.startDate = calendar.startOfDay(for: date)
            item.endDate = item.startDate
            for event in item.scheduleEvents { event.plannedStart.addTimeInterval(shift) }
        }
        stage.participation = .spectator
        stage.notificationMode = .all
        stage.stageRemind1Minute = true
        stage.raceClasses = try context.fetch(FetchDescriptor<RaceClass>())
        championship.raceClasses = stage.raceClasses
        stage.classesConfigured = true
        guard let row = round.events.first(where: { $0.sourceRow == scenario.fixedLocalTimeRow }),
              let midnight = calendar.dateInterval(of: .day, for: anchor)?.end
        else { throw OfficialSchedule.Failure.invalid }
        let time = midnight.addingTimeInterval(-300)
        // The importer rejects a personal row starting at exactly the same instant.
        let shift = time.timeIntervalSince(anchor).truncatingRemainder(dividingBy: 60) == 0 ? 1.0 : 0
        let night = ScheduleEvent(title: "RATS · " + row.title, plannedStart: time.addingTimeInterval(shift),
                                  plannedDuration: row.durationMinutes, stage: stage)
        context.insert(night)
        night.notificationID = Self.key(row.sourceRow)
        for group in stage.raceClasses where row.classShortNames.contains(group.shortName) {
            context.insert(EventClass(scheduleEvent: night, raceClass: group))
        }
        for role in try context.fetch(FetchDescriptor<Role>()) where row.roleShortNames.contains(role.shortName) {
            context.insert(EventRole(scheduleEvent: night, role: role))
        }
        stage.endDate = max(SchedulePresentation.end(night), anchor.addingTimeInterval(45 * 60))
        let initial = try edition([])
        stage.scheduleTimeZoneIdentifier = initial.zone
        try context.save()
        _ = try apply(initial)
    }

    private func edition(_ edits: Set<Change>) throws -> OfficialSchedule {
        // V2 has a single source day. Keep all relative starts on it even at midnight.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        if calendar.component(.hour, from: start) == 23 {
            calendar.timeZone = TimeZone(secondsFromGMT: 10800)!
        }
        let clock = DateFormatter()
        clock.locale = Locale(identifier: "en_US_POSIX")
        clock.calendar = calendar
        clock.timeZone = calendar.timeZone
        clock.dateFormat = "yyyy-MM-dd"
        let day = clock.string(from: start)
        clock.dateFormat = "HH:mm:ss"
        var offsets = scenario.offsetMinutesBySourceRow
        var events = source.events.filter { $0.sourceRow != scenario.fixedLocalTimeRow }
        for edit in scenario.updates {
            if edits.contains(.move), let id = edit.moveRow { offsets[String(id)] = edit.offsetMinutes }
            if edits.contains(.cancel), let id = edit.cancelRow { events.removeAll { $0.sourceRow == id } }
            if edits.contains(.add), let row = edit.addRow {
                events.append(row)
                offsets[String(row.sourceRow)] = edit.offsetMinutes
            }
        }
        let rows = try events.map { row -> OfficialSchedule.Row in
            guard let offset = offsets[String(row.sourceRow)] else { throw OfficialSchedule.Failure.invalid }
            let time = start.addingTimeInterval(Double(offset * 60))
            let end = time.addingTimeInterval(Double(row.durationMinutes * 60))
            return .init(id: Self.key(row.sourceRow), title: "RATS · " + row.title, start: clock.string(from: time),
                         end: clock.string(from: end), next_day: !calendar.isDate(time, inSameDayAs: end),
                         minutes: row.durationMinutes, roles: row.roleShortNames, classes: row.classShortNames,
                         kind: row.isRace ? "race" : "other")
        }
        return OfficialSchedule(schemaVersion: 2, version: edits.count + 1, id: publicationID, versionId: UUID(),
                                series: stage.season?.championship?.name ?? "RATS", stage: stage.name,
                                day: day, zone: calendar.timeZone.identifier, rows: rows)
    }
    private func apply(_ publication: OfficialSchedule) throws -> [String] {
        let context = container.mainContext
        let summary = try publication.applyWithSummary(to: stage, context: context)
        for event in stage.scheduleEvents {
            if let key = event.officialSessionID { event.notificationID = key }
        }
        try context.save()
        return summary
    }

    func update(_ change: Change) throws -> [String] {
        guard !changes.contains(change) else { return [] }
        let next = changes.union([change])
        let summary = try apply(edition(next))
        changes = next
        return summary
    }

    func stop() async {
        stage.notificationMode = .none
        stage.participation = .unspecified
        _ = await NotificationManager.shared.restoreFallback(for: stage)
    }
}
