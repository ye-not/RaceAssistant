import Foundation
import Combine
import UserNotifications
import WatchConnectivity

// Save bytes and ordering metadata together. Never order different phone installations
// by wall clock. A new source needs an explicit re-pair/reset policy.
struct WatchInbox: Codable {
    private static let key = "raceassistant.watch.inbox.v2"
    let bytes: Data
    let sentAt: Double
    let revision: WatchRevision?

    static func load(_ defaults: UserDefaults) -> Self? {
        if let stored = defaults.data(forKey: key) {
            return try? JSONDecoder().decode(Self.self, from: stored)
        }
        guard let data = defaults.data(forKey: "raceassistant.watch.schedule.v1") else { return nil }
        return Self(bytes: data, sentAt: defaults.double(forKey: "raceassistant.watch.schedule.revision"), revision: nil)
    }

    func save(_ defaults: UserDefaults) throws {
        if revision != nil {
            defaults.set(try JSONEncoder().encode(self), forKey: Self.key)
        } else {
            defaults.set(bytes, forKey: "raceassistant.watch.schedule.v1")
            defaults.set(sentAt, forKey: "raceassistant.watch.schedule.revision")
        }
    }

    func canReplace(_ current: Self?) -> Bool {
        guard sentAt.isFinite, sentAt >= 0 else { return false }
        if let revision {
            guard revision.sequence > 0 else { return false }
            guard let previous = current?.revision else { return true }
            return revision.source == previous.source &&
                (revision.sequence > previous.sequence || (revision == previous && bytes == current?.bytes))
        }
        return current?.revision == nil && sentAt >= (current?.sentAt ?? 0)
    }
}

// A tap may follow an automatic foreground request immediately. Throttle only
// automatic requests and ignore completions belonging to a superseded request.
struct WatchRefresh {
    private(set) var pending: UUID?
    private(set) var message = ""
    private var lastRequest = Date.distantPast

    private(set) var retryManual = false

    mutating func begin(manual: Bool, reachable: Bool, now: Date, needsUnlock: Bool = false) -> UUID? {
        guard reachable else {
            pending = nil
            lastRequest = .distantPast
            retryManual = retryManual || manual
            message = needsUnlock ? String(localized: "Разблокируйте iPhone после перезапуска") : String(localized: "Нет связи с iPhone")
            return nil
        }
        guard manual || (pending == nil && now.timeIntervalSince(lastRequest) > 5) else { return nil }
        retryManual = false
        lastRequest = now
        let request = UUID()
        pending = request
        message = "Обновление…"
        return request
    }

    mutating func finish(_ request: UUID, message: String) {
        guard pending == request else { return }
        pending = nil
        self.message = message
    }

    mutating func received(available: Bool) {
        pending = nil
        message = available ? "Расписание получено" : "Нет выбранного этапа с расписанием"
    }
}

@MainActor
final class WatchConnectivityManager: NSObject, ObservableObject {
    static let shared = WatchConnectivityManager()
    @Published private(set) var scheduleData: WatchScheduleData?
    @Published private(set) var activationState: WCSessionActivationState = .notActivated
    @Published private(set) var isReachable = false

    private var inbox = WatchInbox.load(.standard)
    private var appliedData: Data?
    private var pending: (schedule: WatchScheduleData, data: Data, token: String?)?
    private var applyingNotifications = false
    @Published private(set) var refresh = WatchRefresh()
    var snapshotDate: Date? {
        guard let stamp = inbox?.sentAt, stamp > 0 else { return nil }
        return Date(timeIntervalSince1970: stamp)
    }

    private override init() {
        super.init()
        if let data = inbox?.bytes {
            scheduleData = try? JSONDecoder().decode(WatchScheduleData.self, from: data)
        }
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        session.delegate = self
        session.activate()
    }

    func refreshStatus(manual: Bool = false) {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        activationState = session.activationState
        isReachable = activationState == .activated && session.isReachable
        if activationState == .activated { receive(session.receivedApplicationContext) }
        let direct = manual || refresh.retryManual
        guard let request = refresh.begin(manual: direct, reachable: isReachable, now: .now,
            needsUnlock: activationState == .activated && session.iOSDeviceNeedsUnlockAfterRebootForReachability)
        else { return }
        let failed: (Error) -> Void = { _ in
            Task { @MainActor in
                self.refresh.finish(request, message: "Ошибка связи. Повторите запрос")
            }
        }
        if direct {
            session.sendMessage(["requestSchedule": true], replyHandler: { payload in
                Task { @MainActor in
                    guard self.refresh.pending == request else { return }
                    self.receive(payload, request: request)
                    self.refresh.finish(request, message: "Не удалось получить расписание")
                }
            }, errorHandler: failed)
        } else {
            // Keep the no-reply path for older iPhone builds.
            session.sendMessage(["requestSchedule": true], replyHandler: nil, errorHandler: failed)
        }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(12))
            self.refresh.finish(request, message: "Нет ответа iPhone. Повторите запрос")
        }
    }

    private func receive(_ payload: [String: Any], request: UUID? = nil) {
        guard let data = payload["schedule"] as? Data else { return }
        do {
            let revision: WatchRevision?
            if let raw = payload["revision"] {
                guard let encoded = raw as? Data else { return }
                revision = try JSONDecoder().decode(WatchRevision.self, from: encoded)
            } else {
                revision = nil
            }
            let candidate = WatchInbox(bytes: data, sentAt: payload["sentAt"] as? Double ?? 0, revision: revision)
            guard candidate.canReplace(inbox) else {
                if let request, let previous = inbox?.revision, let revision, previous.source != revision.source {
                    refresh.finish(request, message: "Другая установка iPhone. Сохранена прежняя версия")
                }
                return
            }
            let isNew = candidate.revision != inbox?.revision || candidate.sentAt != inbox?.sentAt ||
                candidate.bytes != inbox?.bytes
            let schedule = try JSONDecoder().decode(WatchScheduleData.self, from: data)
            guard Set(schedule.events.map(\.id)).count == schedule.events.count,
                  schedule.stageAvailable != false || schedule.events.isEmpty else { return }
            let token = payload["syncToken"] as? String
            try candidate.save(.standard)
            inbox = candidate
            scheduleData = schedule
            if isNew || request != nil { refresh.received(available: schedule.stageAvailable != false) }
            // Serialize notification replacement; a newer payload replaces queued work.
            pending = (schedule, data, token)
            guard !applyingNotifications else { return }
            applyingNotifications = true
            Task {
                if appliedData == nil { await WatchNotificationManager.shared.requestPermission() }
                while let job = pending {
                    pending = nil
                    if appliedData != job.data {
                        await WatchNotificationManager.shared.reschedule(schedule: job.schedule)
                        appliedData = job.data
                    }
                    if pending == nil, let token = job.token {
                        await acknowledge(token, schedule: job.schedule)
                    }
                }
                applyingNotifications = false
            }
        } catch {
            // Keep the last valid cache if the new payload cannot be decoded.
            print("Watch decode error: \(error)")
        }
    }

    private func acknowledge(_ token: String, schedule: WatchScheduleData) async {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        let requests = await center.pendingNotificationRequests()
        guard pending == nil else { return }
        let allowed = settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional
        let expected = schedule.reminders(after: Date())
        let accepted = expected.filter { reminder in
            requests.contains { request in
                request.identifier == reminder.watchID &&
                    reminder.matches((request.trigger as? UNCalendarNotificationTrigger)?.nextTriggerDate())
            }
        }
        let session = WCSession.default
        var payload: [String: Any] = [
            "scheduleAcknowledged": token,
            "notificationsAllowed": allowed,
            "notificationCount": accepted.count
        ]
        if let revision = inbox?.revision {
            payload["receipt"] = try? JSONEncoder().encode(WatchReceipt(revision: revision, accepted: accepted))
        } else {
            // Old phones remove all fallback requests when this flag is true.
            payload["notificationsAllowed"] = allowed && !expected.isEmpty && accepted == expected
        }
        let message = payload
        if session.isReachable {
            session.sendMessage(message, replyHandler: nil) { _ in session.transferUserInfo(message) }
        } else {
            session.transferUserInfo(message)
        }
    }
}

extension WatchConnectivityManager: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState,
                             error: Error?) {
        Task { @MainActor in self.refreshStatus() }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        Task { @MainActor in self.refreshStatus() }
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        Task { @MainActor in self.receive(applicationContext) }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        Task { @MainActor in self.receive(message) }
    }
}
