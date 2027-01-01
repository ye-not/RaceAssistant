import SwiftUI
import SwiftData
import Network

@MainActor @Observable
final class ServerStatus {
    enum Source: String, CaseIterable { case schedules, links, updates }
    static let visible = true // Internal testing only. Hide before a public release.
    static let shared = ServerStatus()
    private let defaults: UserDefaults
    private(set) var checked: Date?
    private(set) var updated: Date?
    private(set) var errors: [Source: String] = [:]
    private var running = Set<Source>()
    var busy: Bool { !running.isEmpty }
    var error: String? { Source.allCases.compactMap { errors[$0] }.first }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        checked = defaults.object(forKey: "server.checked") as? Date
        updated = defaults.object(forKey: "server.updated") as? Date
        for source in Source.allCases {
            errors[source] = defaults.string(forKey: "server.error." + source.rawValue)
        }
    }

    func begin(_ source: Source) { running.insert(source) }
    func finish(_ source: Source, error: String?, cancelled: Bool = false, now: Date = .now) {
        running.remove(source)
        guard !cancelled else { return }
        errors[source] = error
        defaults.set(error, forKey: "server.error." + source.rawValue)
        if error == nil && errors.isEmpty && !busy {
            checked = now
            defaults.set(now, forKey: "server.checked")
        }
    }

    // Only after a successful local write, never from an HTTP status alone.
    func changed(now: Date = .now) {
        updated = now
        defaults.set(now, forKey: "server.updated")
    }

    func title(enabled: Bool) -> String {
        if !enabled { return String(localized: "Синхронизация отключена") }
        if busy { return String(localized: "Выполняется обновление") }
        if error != nil { return String(localized: "Ошибка синхронизации") }
        if checked == nil { return String(localized: "Подключение ещё не проверялось") }
        return String(localized: "Последняя проверка успешна")
    }

    func refresh(_ context: ModelContext, inbox: UpdateInbox) async {
        guard !busy, let base = ContentAPI.endpoint(""), AppStores.current.demo == nil else { return }
        _ = await ScheduleSync.shared.discover(context, base: base, manual: true)
        guard !Task.isCancelled, AppStores.current.demo == nil else { return }
        await inbox.refresh()
        guard !Task.isCancelled, AppStores.current.demo == nil else { return }
        await OfficialContent.shared.refresh()
    }

    // Only a transition from offline to online triggers a recovery check.
    func recover(_ context: ModelContext, inbox: UpdateInbox) async {
        guard ContentAPI.endpoint("") != nil, AppStores.current.demo == nil else { return }
        let monitor = NWPathMonitor()
        let paths = AsyncStream<Bool>(bufferingPolicy: .bufferingNewest(1)) { stream in
            monitor.pathUpdateHandler = { path in stream.yield(path.status == .satisfied) }
            stream.onTermination = { _ in monitor.cancel() }
            monitor.start(queue: DispatchQueue(label: "RA.reconnect"))
        }
        var offline = false
        for await online in paths {
            defer { offline = !online }
            guard online, offline else { continue }
            do { try await Task.sleep(for: .seconds(2)) } catch { break }
            // The request started before the outage may still be timing out.
            for _ in 0..<45 where busy {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
            guard monitor.currentPath.status == .satisfied else { continue }
            await refresh(context, inbox: inbox)
        }
    }
}

struct ServerStatusSection: View {
    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var scenePhase
    let inbox: UpdateInbox
    private let status = ServerStatus.shared
    private var enabled: Bool { ContentAPI.endpoint("") != nil && AppStores.current.demo == nil }
    @State private var checking = false
    @State private var testing = false
    @State private var results = [String]()
    @State private var successes = 0

    private func stamp(_ value: Date?) -> String {
        value?.formatted(date: .abbreviated, time: .standard) ?? "—"
    }

    var body: some View {
        Section("Синхронизация с сервером") {
            Text(status.title(enabled: enabled)).accessibilityIdentifier("sync.state")
            LabeledContent("Успешная проверка", value: stamp(status.checked))
            LabeledContent("Обновление данных", value: stamp(status.updated))
            if enabled, let error = status.error {
                Text(error).font(.footnote).foregroundStyle(.secondary)
            }
            Button("Проверить обновления") { checking = true }
                .disabled(!enabled || checking || status.busy || testing)
            if enabled {
                Button(testing ? "Остановить проверку HTTPS" : "Проверить HTTPS · 30 запросов") {
                    testing.toggle()
                }.disabled(!testing && (checking || status.busy))
                if !results.isEmpty {
                    Text("Успешно: \(successes) из \(results.count)")
                    ShareLink(item: results.joined(separator: "\n")) {
                        Label("Поделиться результатами", systemImage: "square.and.arrow.up")
                    }
                }
                Text("Для сравнения сетей запускайте проверку отдельно на Wi-Fi и сотовой связи. Оставьте экран открытым. Результаты содержат только время и статус.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .task(id: checking) {
            guard checking else { return }
            defer { checking = false }
            await status.refresh(context, inbox: inbox)
        }
        .task(id: testing) {
            guard testing else { return }
            results = []
            successes = 0
            for _ in 0..<30 {
                guard !Task.isCancelled, let base = ContentAPI.endpoint("") else { return }
                let time = Date.now.ISO8601Format()
                let result = await HTTPSProbe.check(base)
                guard !Task.isCancelled else { return }
                results.append(time + " " + result)
                if result == "HTTP 200" { successes += 1 }
                if results.count < 30 {
                    do { try await Task.sleep(for: .seconds(2)) } catch { return }
                }
            }
            testing = false
        }
        .onChange(of: scenePhase) { _, phase in if phase == .background { testing = false } }
        .onDisappear { testing = false }
    }
}

enum HTTPSProbe {
    // ScheduleTransport uses a fresh ephemeral client for a non-shared session.
    static func check(_ base: URL) async -> String {
        let session = ContentAPI.makeSession()
        defer { session.invalidateAndCancel() }
        do {
            let request = URLRequest(url: base.appending(path: "v2/schedules"), cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
            let (bytes, response) = try await ScheduleTransport.load(request, session: session, limit: 2_000_000)
            guard let http = response as? HTTPURLResponse else { return "HTTP ?" }
            if http.statusCode == 200 { _ = try ScheduleIndex.decode(bytes) }
            return "HTTP \(http.statusCode)"
        } catch let error as URLError { return "URL \(error.errorCode)" }
        catch { return "Invalid index" }
    }
}
