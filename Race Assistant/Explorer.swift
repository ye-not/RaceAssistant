import Foundation
import SwiftData

// Search only. Neither import nor identity matching uses these names or keys.
enum ExplorerSearch {
    // Owner's starting series list and canonical spellings from the bundled catalog.
    static let seriesNames: [String: [String]] = [
        "Formula 1": ["F1", "Формула 1", "Ф1"],
        "FIA Formula 2 Championship": ["F2", "Формула 2", "Ф2"],
        "FIA Formula 3 Championship": ["F3", "Формула 3", "Ф3"],
        "ABB FIA Formula E World Championship": ["FIA Formula E", "Формула E"],
        "FIA WEC": ["FIA World Endurance Championship"],
        "European Le Mans Series": ["ELMS"],
        "СМП РСКГ": ["Российская серия кольцевых гонок"],
        "REC": ["Russian Endurance Challenge"],
        "RDS GP": ["Russian Drift Series GP"],
        "RDRC": ["Russian Drag Racing Championship"]
    ]
    private static let latin = Dictionary(uniqueKeysWithValues: zip(
        Array("абвгдеёжзийклмнопрстуфхцчшщъыьэюя"),
        ["a","b","v","g","d","e","e","zh","z","i","y","k","l","m","n","o","p","r","s","t","u","f","kh","ts","ch","sh","shch","","y","","e","yu","ya"]
    ))

    static func key(_ raw: String) -> String {
        let lower = raw.lowercased().replacingOccurrences(of: "ё", with: "е")
        return lower.map { latin[$0] ?? String($0) }.joined()
            .folding(options: [.diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .filter { $0.isLetter || $0.isNumber }
    }

    static func country(_ value: String) -> String {
        let raw = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard raw.count == 2 else { return raw }
        return Locale(identifier: "ru_RU").localizedString(forRegionCode: raw.uppercased()) ?? raw
    }

    static func fields(_ circuit: Circuit) -> [String] {
        var names = [circuit.name, circuit.shortName, circuit.city, circuit.country, country(circuit.country)]
        if circuit.name == "NRing Circuit" { names.append("Nring Curcuit") }
        return names + circuit.configurations.filter { !$0.isArchived }.map(\.name)
    }

    static func matches(_ fields: [String], term: String) -> Bool {
        term.isEmpty || fields.contains { key($0).contains(term) }
    }
}

@MainActor
extension Championship {
    func setFollowed(_ value: Bool, in context: ModelContext) throws {
        let old = isFollowed
        isFollowed = value
        do { try context.save() } catch { isFollowed = old; throw error }
        PhoneWatchConnectivityManager.shared.sendPreferredStage()
        let inherited = seasons.flatMap(\.stages).filter {
            $0.explicitParticipation == .unspecified && $0.notificationMode == .myRole
        }
        Task {
            for stage in inherited {
                await NotificationManager.shared.rescheduleNotifications(for: stage)
            }
        }
    }
}

struct ExplorerItem: Identifiable {
    enum Object { case series(Championship), track(Circuit) }
    let object: Object
    let id: PersistentIdentifier
    let name: String
    let fields: [String]
    let discipline: String?
    let countries: [String]
    let next: Stage?
    let events: [Stage]

    func matchingEvents(_ term: String, scope: EventScope, upcomingOnly: Bool) -> [Stage] {
        guard !term.isEmpty else { return [] }
        let candidates = upcomingOnly ? SchedulePresentation.upcoming(events, now: .now) : events
        return candidates.filter { scope.includes($0) && ExplorerSearch.matches([$0.searchTerms], term: term) }
    }

    var followed: Bool {
        switch object {
        case .series(let series): series.isFollowed
        case .track(let track): track.followsCircuit
        }
    }

    @MainActor
    init(_ series: Championship, now: Date) {
        object = .series(series)
        id = series.persistentModelID
        name = series.name
        fields = [series.name] + (ExplorerSearch.seriesNames[series.name] ?? []) + series.seasons.flatMap(\.stages).map(\.searchTerms)
        discipline = Grandstand.disciplines[series.name]
        let stages = series.seasons.flatMap(\.stages)
        countries = Array(Set(stages.compactMap { $0.circuit?.country.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty })).sorted()
        events = stages
        next = Self.nearest(stages, now: now)
    }

    @MainActor
    init(_ track: Circuit, stages: [Stage], now: Date) {
        object = .track(track)
        id = track.persistentModelID
        name = track.name
        fields = ExplorerSearch.fields(track) + stages.map(\.searchTerms)
        discipline = nil
        let country = ExplorerSearch.country(track.country)
        countries = country.isEmpty ? [] : [country]
        events = stages
        next = Self.nearest(stages, now: now)
    }

    @MainActor
    private static func nearest(_ stages: [Stage], now: Date) -> Stage? {
        SchedulePresentation.upcoming(stages, now: now).min {
            if $0.startDate != $1.startDate { return $0.startDate < $1.startDate }
            return $0.name < $1.name
        }
    }

    @MainActor
    static func tracks(_ circuits: [Circuit], stages: [Stage], now: Date) -> [Self] {
        let grouped = Dictionary(grouping: stages) { ($0.circuit ?? $0.circuitConfiguration?.circuit)?.persistentModelID }
        return circuits.map { Self($0, stages: grouped[$0.persistentModelID] ?? [], now: now) }
    }
}

struct ExplorerOptions {
    enum Order: String, CaseIterable {
        case name = "По названию"
        case date = "Ближайшие сначала"
        case favorites = "Подписки сначала"
    }
    var order: Order = .name
    var discipline: String?
    var country: String?
    var followed = false
    var upcoming = false
    var championships: Set<PersistentIdentifier> = []
    var eventScope = EventScope.all
    var count: Int { [!championships.isEmpty, eventScope != .all, discipline != nil, country != nil, followed, upcoming].filter { $0 }.count }

    // Resolve every event constraint on the same stage, including the card's date.
    @MainActor
    func results(_ items: [ExplorerItem], query: String = "", now: Date = .now) -> [ExplorerItem] {
        let term = ExplorerSearch.key(query)
        let constrained = discipline != nil || !championships.isEmpty || eventScope != .all || upcoming
        let candidates = items.compactMap { item -> ExplorerItem? in
            guard constrained, case .track(let track) = item.object else { return item }
            let stages = item.events.filter { stage in
                if let discipline, Grandstand.discipline(stage) != discipline { return false }
                if !championships.isEmpty {
                    guard let id = stage.season?.championship?.persistentModelID,
                          championships.contains(id) else { return false }
                }
                return eventScope.includes(stage)
            }
            let matching = upcoming ? SchedulePresentation.upcoming(stages, now: now) : stages
            return matching.isEmpty ? nil : ExplorerItem(track, stages: matching, now: now)
        }
        return candidates.filter { item in
            if followed && !item.followed { return false }
            if upcoming && item.next == nil { return false }
            if case .series = item.object, let discipline, (item.discipline ?? "") != discipline { return false }
            if let country, !(country.isEmpty ? item.countries.isEmpty : item.countries.contains(country)) { return false }
            return ExplorerSearch.matches(item.fields, term: term)
        }.sorted { lhs, rhs in
            if order == .favorites && lhs.followed != rhs.followed { return lhs.followed }
            if order == .date {
                let a = lhs.next?.startDate ?? .distantFuture
                let b = rhs.next?.startDate ?? .distantFuture
                if a != b { return a < b }
            }
            let compared = lhs.name.localizedStandardCompare(rhs.name)
            if compared != .orderedSame { return compared == .orderedAscending }
            return lhs.id < rhs.id
        }
    }
}
