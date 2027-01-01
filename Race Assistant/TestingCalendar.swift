import SwiftUI
import SwiftData

enum MotorsportKind: String, Codable {
    case race, test
}

extension Stage {
    var eventKind: MotorsportKind {
        get { eventKindRaw.flatMap(MotorsportKind.init(rawValue:)) ?? .race }
        set { eventKindRaw = newValue.rawValue }
    }
    var isTesting: Bool { eventKind == .test }
    var testInfo: TestingCalendar.Entry? {
        guard isTesting, let testingID else { return nil }
        return TestingCalendar.entries.first { $0.id == testingID }
    }
    var searchTerms: String { name + (isTesting ? " Тесты Test" : " Соревнования Race") }
}

extension Season {
    var championshipRounds: [Stage] { stages.filter { !$0.isTesting } }
}

enum EventScope: String, CaseIterable {
    case all, races, tests
    var title: String {
        switch self {
        case .all: "Все события"
        case .races: "Соревнования"
        case .tests: "Тесты"
        }
    }
    func includes(_ stage: Stage) -> Bool { self == .all || (self == .tests) == stage.isTesting }
}

struct EventFilter: View {
    @Binding var scope: EventScope
    var body: some View {
        Picker("Тип мероприятия", selection: $scope) {
            ForEach(EventScope.allCases, id: \.self) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented)
        .accessibilityIdentifier("eventFilter")
    }
}

struct TestingBadge: View {
    let stage: Stage
    var body: some View {
        if stage.isTesting {
            Label(stage.testInfo?.preliminary == true && stage.scheduleUpdatedAt == nil
                  ? "Тесты · предварительно" : "Тесты", systemImage: "testtube.2")
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(.secondary.opacity(0.12), in: Capsule())
        }
    }
}

enum TestingCalendar {
    struct Entry: Decodable {
        struct Row: Decodable {
            let day, from, to, title: String
        }
        let id, series, season, title, circuit, start, end, zone, source, checked: String
        let preliminary, existing: Bool
        let rows: [Row]
    }

    static let entries: [Entry] = {
        guard let url = Bundle.main.url(forResource: "OfficialTests", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([Entry].self, from: data)) ?? []
    }()

    @MainActor static func install(_ context: ModelContext, defaults: UserDefaults = .standard) throws {
        let key = "raceassistant.officialTesting.2027.v1"
        guard !defaults.bool(forKey: key), !context.hasChanges else { return }
        let seasons = try context.fetch(FetchDescriptor<Season>())
        guard !seasons.isEmpty else { return }
        let tracks = try context.fetch(FetchDescriptor<Circuit>())
        let stages = try context.fetch(FetchDescriptor<Stage>())
        let invalid = CocoaError(.fileReadCorruptFile)
        guard !entries.isEmpty, Set(entries.map(\.id)).count == entries.count else { throw invalid }
        let date = DateFormatter()
        date.locale = Locale(identifier: "en_US_POSIX")
        date.dateFormat = "yyyy-MM-dd"
        let time = DateFormatter()
        time.locale = date.locale
        time.dateFormat = "yyyy-MM-dd HH:mm"
        do {
            for item in entries {
                guard !stages.contains(where: { $0.testingID == item.id }) else { continue }
                let candidates = seasons.filter {
                    $0.championship?.name == item.series && $0.displayName == item.season
                }
                let circuits = tracks.filter { $0.name == item.circuit }
                guard candidates.count == 1, let season = candidates.first,
                      circuits.count == 1, let circuit = circuits.first else { continue }
                guard let start = date.date(from: item.start), let end = date.date(from: item.end),
                      start <= end, let zone = TimeZone(identifier: item.zone) else { throw invalid }
                let matches = season.stages.filter { $0.name == item.title }
                let stage: Stage
                if item.existing {
                    guard matches.count == 1, let prior = matches.first, prior.circuit === circuit,
                          prior.testingID == nil, prior.eventKindRaw == nil,
                          date.string(from: prior.startDate) == item.start,
                          date.string(from: prior.endDate) == item.end else { continue }
                    stage = prior
                } else {
                    guard matches.isEmpty else { continue }
                    stage = Stage(name: item.title, startDate: start, endDate: end, season: season, circuit: circuit)
                    context.insert(stage)
                }
                stage.eventKind = .test
                stage.testingID = item.id
                guard stage.scheduleEvents.isEmpty, stage.officialSnapshot == nil,
                      stage.scheduleUpdatedAt == nil else { continue }
                stage.scheduleTimeZoneIdentifier = stage.scheduleTimeZoneIdentifier ?? item.zone
                time.timeZone = zone
                for row in item.rows {
                    guard row.day >= item.start, row.day <= item.end,
                          let from = time.date(from: row.day + " " + row.from),
                          let to = time.date(from: row.day + " " + row.to), to > from else { throw invalid }
                    context.insert(ScheduleEvent(title: row.title, plannedStart: from,
                        plannedDuration: Int(to.timeIntervalSince(from) / 60), stage: stage))
                }
            }
            try context.save()
            defaults.set(true, forKey: key)
        } catch {
            context.rollback()
            throw error
        }
    }
}
