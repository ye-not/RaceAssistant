import Foundation
import SwiftData
import SwiftUI

enum ContentAPI {
    // Reuse TLS connections across the three feeds. No cookies, credentials or disk cache.
    nonisolated static let session = makeSession()

    nonisolated static func makeSession(protocols: [AnyClass]? = nil) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        if let protocols { config.protocolClasses = protocols }
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 15
        return URLSession(configuration: config)
    }

    static func resolve(mode: String?, testBase: String?, local: String?, host: String? = nil) -> URL? {
        #if DEBUG && targetEnvironment(simulator)
        if let local {
            guard let url = URL(string: local), url.scheme == "http", url.host == "127.0.0.1",
                  url.user == nil, url.password == nil, url.fragment == nil, url.query == nil,
                  (1...65535).contains(url.port ?? 80) else { return nil }
            return url
        }
        if mode == "testing", let testBase, let url = RaceUpdate.https(testBase),
           url.query == nil, url.fragment == nil, url.host?.lowercased() != host?.lowercased() { return url }
        #endif
        guard mode == "production", let host, host.hasPrefix("api."),
              let base = RaceUpdate.https("https://" + host), base.host == host,
              base.port == nil, base.path.isEmpty, base.query == nil, base.fragment == nil else { return nil }
        return base
    }

    static func endpoint(_ path: String) -> URL? {
        var mode = Bundle.main.object(forInfoDictionaryKey: "RAContentMode") as? String
        var local: String?
        var testBase: String?
        #if DEBUG && targetEnvironment(simulator)
        local = ProcessInfo.processInfo.environment["RA_LOCAL_CONTENT"]
        testBase = Bundle.main.object(forInfoDictionaryKey: "RAContentBase") as? String
        if ProcessInfo.processInfo.environment["RA_TEST_PRODUCTION"] == "1" { mode = "production" }
        #endif
        let host = Bundle.main.object(forInfoDictionaryKey: "RAProductionHost") as? String
        return resolve(mode: mode, testBase: testBase, local: local, host: host)?.appending(path: path)
    }
}

struct LinkPair: Equatable {
    let timing, stream: String?
    enum Level { case stage, series, circuit }

    static func resolve(_ levels: [(Level, LinkPair)], _ field: KeyPath<LinkPair, String?>) -> (URL, Level)? {
        for (level, pair) in levels {
            if let raw = pair[keyPath: field], let url = ResourceLink.url(raw), url.port != 0,
               (url.port ?? 443) <= 65535 { return (url, level) }
        }
        return nil
    }
}

enum ContentIndex {
    struct Entry: Decodable {
        let id, name, kind: String
        let series, season, day, testing, city, country, timing, stream: String?
    }

    static let entries: [Entry] = {
        guard let file = Bundle.main.url(forResource: "OfficialContent", withExtension: "plist"),
              let data = try? Data(contentsOf: file) else { return [] }
        return (try? PropertyListDecoder().decode([Entry].self, from: data)) ?? []
    }()
    static let byID = Dictionary(uniqueKeysWithValues: entries.map { ($0.id, $0) })

    // Resolve only the first unambiguous binding. A later rename or date change must not reassign it.
    static func bind(_ context: ModelContext) throws {
        guard !context.hasChanges else { return }
        let series = try context.fetch(FetchDescriptor<Championship>())
        let circuits = try context.fetch(FetchDescriptor<Circuit>())
        let stages = try context.fetch(FetchDescriptor<Stage>())
        let owners = Set(series.compactMap(\.contentID) + circuits.compactMap(\.contentID) + stages.compactMap(\.contentID))
        let names = Dictionary(grouping: series, by: \.name)
        let tracks = Dictionary(grouping: circuits, by: \.name)
        let events = Dictionary(grouping: stages, by: \.name)
        let tests = Dictionary(grouping: stages.filter(\.isTesting), by: \.testingID)
        let dates = DateFormatter()
        dates.locale = Locale(identifier: "en_US_POSIX")
        dates.dateFormat = "yyyy-MM-dd"
        for row in entries where !owners.contains(row.id) {
            switch row.kind {
            case "series":
                if let matches = names[row.name], matches.count == 1, matches[0].contentID == nil {
                    matches[0].contentID = row.id
                }
            case "circuit":
                let matches = (tracks[row.name] ?? []).filter {
                    $0.country == row.country && ($0.city == row.city ||
                        (row.name == "Smolensk Ring" && $0.city == "Смоленск") ||
                        (row.name == "Sochi Autodrom" && $0.city == "Сочи"))
                }
                if matches.count == 1, matches[0].contentID == nil { matches[0].contentID = row.id }
            case "stage":
                let matches: [Stage]
                if let testing = row.testing {
                    matches = tests[testing] ?? []
                } else {
                    let candidates = (events[row.name] ?? []).filter {
                        !$0.isTesting && $0.season?.displayName == row.season && $0.season?.championship?.name == row.series
                    }
                    matches = candidates.filter { dates.string(from: $0.startDate) == row.day }
                }
                if matches.count == 1, matches[0].contentID == nil { matches[0].contentID = row.id }
            default: break
            }
        }
        if context.hasChanges {
            do { try context.save() } catch { context.rollback(); throw error }
        }
    }
}

struct LinkFeed: Decodable {
    struct Row: Decodable, Equatable {
        let id: String
        let revision: Int
        let timing, stream: String?
        enum CodingKeys: String, CodingKey { case id, revision, timing, stream }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id)
            revision = try c.decode(Int.self, forKey: .revision)
            // Null explicitly removes an address. A missing field is a broken response.
            timing = try c.decode(String?.self, forKey: .timing)
            stream = try c.decode(String?.self, forKey: .stream)
        }
    }
    let schemaVersion, count: Int
    let complete: Bool
    let links: [Row]

    static func decode(_ data: Data) throws -> [String: Row] {
        guard data.count <= 2_000_000 else { throw URLError(.dataLengthExceedsMaximum) }
        let feed = try JSONDecoder().decode(Self.self, from: data)
        guard feed.schemaVersion == 1, feed.complete, feed.count == feed.links.count else {
            throw URLError(.cannotParseResponse)
        }
        var result: [String: Row] = [:]
        for row in feed.links {
            guard row.revision > 0, !row.id.isEmpty, result[row.id] == nil,
                  [row.timing, row.stream].compactMap({$0}).allSatisfy({
                      $0.count <= 1024 && ResourceLink.url($0) != nil && RaceUpdate.https($0) != nil &&
                      (1...65535).contains(URL(string: $0)?.port ?? 443)
                  }) else { throw URLError(.cannotParseResponse) }
            result[row.id] = row
        }
        return result
    }
}

@Observable final class OfficialContent {
    static let shared: OfficialContent = {
        #if DEBUG && targetEnvironment(simulator)
        if let fixture = ProcessInfo.processInfo.environment["RA_UI_LINKS"],
           let defaults = UserDefaults(suiteName: "RA.UI.OfficialLinks") {
            defaults.removeObject(forKey: key)
            let sample = OfficialContent(defaults: defaults)
            sample.apply(Data(fixture.utf8))
            return sample
        }
        #endif
        return OfficialContent()
    }()
    static let key = "official.links.v1"
    private let defaults: UserDefaults
    private var rows: [String: LinkFeed.Row] = [:]
    private var loading = false
    private(set) var refreshFailed = false
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        reload()
    }
    func reload() {
        rows = defaults.data(forKey: Self.key).flatMap { try? LinkFeed.decode($0) } ?? [:]
    }
    @discardableResult func apply(_ data: Data) -> Bool {
        guard let next = try? LinkFeed.decode(data), rows.allSatisfy({ key, old in
            guard let updated = next[key] else { return false }
            return updated.revision > old.revision || updated == old
        }) else { return false }
        defaults.set(data, forKey: Self.key)
        rows = next
        return true
    }
    func refresh() async {
        guard !loading, let url = ContentAPI.endpoint("v1/links") else { return }
        loading = true
        let report = defaults === UserDefaults.standard ? ServerStatus.shared : nil
        report?.begin(.links)
        var problem: String?
        defer {
            report?.finish(.links, error: problem, cancelled: Task.isCancelled)
            loading = false
        }
        do {
            let data = try await UpdateInbox.download(url, limit: 2_000_000)
            try Task.checkCancellation()
            let previous = rows
            refreshFailed = !apply(data)
            if !refreshFailed && previous != rows { report?.changed() }
            if refreshFailed { problem = String(localized: "Ссылки не обновлены. Проверьте позже.") }
        } catch {
            problem = ScheduleSync.message(error)
            if !Task.isCancelled { refreshFailed = true }
        }
    }
    func pair(_ id: String?, legacy: LinkPair? = nil) -> LinkPair {
        if let id, let row = rows[id] { return LinkPair(timing: row.timing, stream: row.stream) }
        let local = id.flatMap { ContentIndex.byID[$0] }
        return LinkPair(timing: local?.timing ?? legacy?.timing, stream: local?.stream ?? legacy?.stream)
    }
    func levels(_ stage: Stage, legacy: LinkPair? = nil) -> [(LinkPair.Level, LinkPair)] {
        [(.stage, pair(stage.contentID, legacy: legacy)),
         (.series, pair(stage.season?.championship?.contentID)),
         (.circuit, pair((stage.circuit ?? stage.circuitConfiguration?.circuit)?.contentID))]
    }
}

struct OfficialLinksSection: View {
    var stage: Stage?
    var series: Championship?
    var circuit: Circuit?
    @State private var legacy: LinkPair?
    private let content = OfficialContent.shared

    private func button(_ target: (URL, LinkPair.Level), timing: Bool) -> some View {
        Link(destination: target.0) {
            HStack {
                Label(timing ? LocalizedStringKey("Тайминг") : LocalizedStringKey("Трансляция"),
                      systemImage: timing ? "stopwatch" : "play.rectangle")
                Spacer()
                if stage != nil && target.1 != .stage {
                    Text(target.1 == .series ? LocalizedStringKey("От чемпионата") : LocalizedStringKey("От автодрома"))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Image(systemName: "arrow.up.right").font(.caption)
            }
        }.accessibilityIdentifier(timing ? "official.timing" : "official.stream")
    }

    var body: some View {
        let levels: [(LinkPair.Level, LinkPair)] = stage.map { content.levels($0, legacy: legacy) }
            ?? [(series == nil ? .circuit : .series, content.pair(series?.contentID ?? circuit?.contentID))]
        let timing = LinkPair.resolve(levels, \.timing)
        let stream = LinkPair.resolve(levels, \.stream)
        if stage != nil || timing != nil || stream != nil {
            Section("Официальные ссылки") {
                if let timing { button(timing, timing: true) }
                if let stream { button(stream, timing: false) }
                if stage != nil {
                    Group {
                        if timing == nil && stream == nil {
                            Text("Официальные ссылки на тайминг и трансляцию не предоставлены")
                        } else if timing == nil {
                            Text("Ссылка на тайминг не предоставлена")
                        } else if stream == nil {
                            Text("Ссылка на трансляцию не предоставлена")
                        }
                    }.font(.footnote).foregroundStyle(.secondary)
                }
            }.task(id: stage?.persistentModelID) {
                legacy = nil
                guard let stage, let url = StageScheduleFilesView.bundle(for: stage),
                      let data = try? Data(contentsOf: url),
                      let file = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
                legacy = LinkPair(timing: file["timingURL"] as? String, stream: file["streamURL"] as? String)
            }
        }
    }
}
