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
    private var lastRequest = Date.distantPast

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

    func refreshStatus() {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        activationState = session.activationState
        isReachable = session.isReachable
        guard activationState == .activated else { return }
        receive(session.receivedApplicationContext)
        if isReachable, Date().timeIntervalSince(lastRequest) > 5 {
            lastRequest = Date()
            session.sendMessage(["requestSchedule": true], replyHandler: nil) { error in
                print("Запрос расписания: \(error)")
            }
        }
    }

    private func receive(_ payload: [String: Any]) {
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
            guard candidate.canReplace(inbox) else { return }
            let schedule = try JSONDecoder().decode(WatchScheduleData.self, from: data)
            guard Set(schedule.events.map(\.id)).count == schedule.events.count,
                  schedule.stageAvailable != false || schedule.events.isEmpty else { return }
            let token = payload["syncToken"] as? String
            try candidate.save(.standard)
            inbox = candidate
            scheduleData = schedule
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
