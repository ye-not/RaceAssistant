import SwiftUI
import SwiftData

struct RaceUpdate: Codable, Identifiable {
    enum Category: String, Codable {
        case championship, competition, schedule, app, info, maintenance
        var title: String {
            switch self {
            case .championship: "Новый чемпионат"
            case .competition: "Соревнования"
            case .schedule: "Расписание"
            case .app: "Приложение"
            case .info: "Информация"
            case .maintenance: "Технические работы"
            }
        }
        var symbol: String {
            switch self {
            case .championship: "trophy.fill"
            case .competition: "flag.checkered"
            case .schedule: "calendar"
            case .app: "sparkles"
            case .info: "info.circle.fill"
            case .maintenance: "wrench.fill"
            }
        }
    }
    struct Action: Codable {
        enum Kind: String, Codable { case series, stage, circuit, external, history }
        let kind: Kind
        var value: String?
    }
    struct Audience: Codable {
        var subscriptions: [String]?
        var roles: [String]?
    }
    let id: String
    var revision: Int
    let type: Category
    let title, summary, body: String
    var imageURL: String?
    let publishAt, expiresAt: Date
    var priority: Int
    var enabled, hideAfterRead, dismissible: Bool
    var action: Action?
    var audience: Audience?
    var minAppVersion, maxAppVersion: String?

    nonisolated static func https(_ value: String) -> URL? {
        guard let url = URL(string: value), url.scheme?.lowercased() == "https",
              url.host?.isEmpty == false, url.user == nil, url.password == nil else { return nil }
        return url
    }
    func matches(_ user: UpdateReader) -> Bool {
        if let minAppVersion, user.version.compare(minAppVersion, options: .numeric) == .orderedAscending { return false }
        if let maxAppVersion, user.version.compare(maxAppVersion, options: .numeric) == .orderedDescending { return false }
        if let list = audience?.subscriptions, user.subscriptions.isDisjoint(with: list) { return false }
        if let list = audience?.roles, user.roles.isDisjoint(with: list) { return false }
        return true
    }
    var valid: Bool {
        guard !id.isEmpty, id.count <= 100, revision > 0, publishAt < expiresAt,
              !title.isEmpty, title.count <= 120, !summary.isEmpty, summary.count <= 350,
              !body.isEmpty, body.count <= 12000,
              [minAppVersion,maxAppVersion].compactMap({$0}).allSatisfy({
                  $0.wholeMatch(of: #/[0-9]{1,5}\.[0-9]{1,5}\.[0-9]{1,5}/#) != nil
              }) else { return false }
        if let imageURL, Self.https(imageURL) == nil { return false }
        if let action, action.kind != .history {
            guard let value = action.value, !value.isEmpty else { return false }
            if action.kind == .external && Self.https(value) == nil { return false }
        }
        return true
    }
}

struct UpdateReader {
    var version = ReleaseHistory.currentVersion
    var subscriptions = Set<String>()
    var roles = Set<String>()
}

struct UpdateFeed: Codable {
    let schemaVersion: Int
    var messages: [RaceUpdate]
    static func decode(_ data: Data) throws -> Self {
        guard data.count <= 512_000 else { throw URLError(.dataLengthExceedsMaximum) }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let feed = try decoder.decode(Self.self, from: data)
        guard feed.schemaVersion == 1, feed.messages.count <= 100,
              Set(feed.messages.map(\.id)).count == feed.messages.count,
              feed.messages.allSatisfy(\.valid) else { throw URLError(.cannotParseResponse) }
        return feed
    }

    static func sample(now: Date) -> Self {
        Self(schemaVersion: 1, messages: [
            RaceUpdate(id: "demo-calendar", revision: 1, type: .app, title: "Спланируйте гоночную неделю",
                       summary: "Выберите день и добавьте личное событие.",
                       body: "Откройте календарь, выберите неделю или месяц. Звезда отмечает дни с личными планами. Это тестовое сообщение.",
                       publishAt: now, expiresAt: now.addingTimeInterval(86400), priority: 10,
                       enabled: true, hideAfterRead: true, dismissible: true, action: .init(kind: .history)),
            RaceUpdate(id: "demo-info", revision: 1, type: .info, title: "Время на трассе",
                       summary: "Настройте отображение часового пояса.",
                       body: "В разделе «Моё» откройте настройки даты и времени. Это тестовое сообщение.",
                       publishAt: now, expiresAt: now.addingTimeInterval(86400), priority: 2,
                       enabled: true, hideAfterRead: false, dismissible: true)
        ])
    }
}

final class NoUpdateRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

@Observable final class UpdateInbox {
    private struct Cache: Codable {
        var messages = [RaceUpdate]()
        var read = [String:Int]()
        var hidden = [String:Int]()
    }
    private var cache: Cache
    private let defaults: UserDefaults
    private let key: String
    private var loading = false
    private let endpoint: URL?
    private(set) var refreshFailed = false

    static var usingFixture: Bool {
        #if DEBUG && targetEnvironment(simulator)
        ProcessInfo.processInfo.environment["RA_UI_UPDATES"] == "1"
        #else
        false
        #endif
    }

    init(defaults: UserDefaults = .standard, sample: Bool = false) {
        self.defaults = defaults
        endpoint = sample ? nil : ContentAPI.endpoint("v1/updates")
        key = sample ? "updates.test.v1" : "updates.v1"
        #if DEBUG && targetEnvironment(simulator)
        if sample && ProcessInfo.processInfo.environment["RA_UI_FRESH_UPDATES"] == "1" {
            defaults.removeObject(forKey: key)
        }
        #endif
        cache = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(Cache.self, from: $0) } ?? Cache()
        if !cache.messages.allSatisfy(\.valid) || Set(cache.messages.map(\.id)).count != cache.messages.count { cache = Cache() }
        if sample && cache.messages.isEmpty { replace(.sample(now: .now)) }
    }
    static func validCache(_ data: Data) -> Bool {
        guard data.count <= 2_000_000, let value = try? JSONDecoder().decode(Cache.self, from: data) else { return false }
        return value.messages.count <= 100 && value.messages.allSatisfy(\.valid)
            && Set(value.messages.map(\.id)).count == value.messages.count
    }
    private func persist() {
        if let data = try? JSONEncoder().encode(cache) { defaults.set(data, forKey: key) }
    }
    @discardableResult func replace(_ feed: UpdateFeed, now: Date = .now) -> Bool {
        guard !feed.messages.contains(where: { item in
            cache.messages.contains { $0.id == item.id && $0.revision > item.revision }
        }) else { return false }
        cache.messages = feed.messages.filter { $0.enabled && $0.expiresAt.addingTimeInterval(30*86400) > now }
        let ids = Set(cache.messages.map(\.id))
        cache.read = cache.read.filter { ids.contains($0.key) }
        cache.hidden = cache.hidden.filter { ids.contains($0.key) }
        persist()
        return true
    }
    func read(_ item: RaceUpdate) -> Bool { cache.read[item.id] == item.revision }
    func mark(_ items: [RaceUpdate]) {
        for item in items { cache.read[item.id] = item.revision }
        persist()
    }
    func dismiss(_ item: RaceUpdate) {
        guard item.dismissible else { return }
        cache.hidden[item.id] = item.revision
        persist()
    }
    func items(_ reader: UpdateReader, at now: Date, banners: Bool) -> [RaceUpdate] {
        cache.messages.filter {
            guard $0.publishAt <= now, $0.matches(reader) else { return false }
            if !banners { return now < $0.expiresAt || (read($0) && now < $0.expiresAt.addingTimeInterval(30*86400)) }
            return now < $0.expiresAt && cache.hidden[$0.id] != $0.revision && !($0.hideAfterRead && read($0))
        }.sorted { $0.priority == $1.priority ? $0.id < $1.id : $0.priority > $1.priority }
    }
    private var revisions: [String: Int] {
        Dictionary(uniqueKeysWithValues: cache.messages.map { ($0.id, $0.revision) })
    }

    func refresh() async {
        guard !loading else { return }
        if cache.messages.contains(where: { $0.expiresAt.addingTimeInterval(30*86400) <= .now }) {
            replace(.init(schemaVersion: 1, messages: cache.messages))
        }
        guard let endpoint else { return }
        loading = true
        let report = defaults === UserDefaults.standard ? ServerStatus.shared : nil
        report?.begin(.updates)
        var problem: String?
        defer {
            report?.finish(.updates, error: problem, cancelled: Task.isCancelled)
            loading = false
        }
        do {
            let data = try await Self.download(endpoint, limit: 512_000)
            try Task.checkCancellation()
            let feed = try UpdateFeed.decode(data)
            let previous = revisions
            refreshFailed = !replace(feed)
            if !refreshFailed && previous != revisions { report?.changed() }
            if refreshFailed { problem = String(localized: "Сообщения не обновлены. Проверьте позже.") }
        } catch {
            problem = ScheduleSync.message(error)
            if !Task.isCancelled { refreshFailed = true }
        }
    }
    nonisolated static func download(_ url: URL, limit: Int) async throws -> Data {
        let (bytes, response) = try await ContentAPI.session.bytes(from: url, delegate: NoUpdateRedirect())
        var complete = false
        defer { if !complete { bytes.task.cancel() } }
        guard response.url == url, (response as? HTTPURLResponse)?.statusCode == 200,
              response.expectedContentLength <= limit else { throw URLError(.badServerResponse) }
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else { throw URLError(.dataLengthExceedsMaximum) }
            data.append(byte)
        }
        complete = true
        return data
    }
}
