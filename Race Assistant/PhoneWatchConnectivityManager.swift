import Foundation
import SwiftData
import Combine
import WatchConnectivity
import UserNotifications

// A receipt is scoped to a single transmission. An old-format ACK may confirm
// transport, but never transfers ownership of a reminder.
struct PhoneWatchDelivery {
    let token: String
    let revision: WatchRevision
    let expected: Set<WatchReminder>
    private(set) var acknowledged = false
    private(set) var accepted = Set<WatchReminder>()

    mutating func confirm(token: String, allowed: Bool, receipt: WatchReceipt?) -> Bool {
        guard token == self.token, !acknowledged else { return false }
        if let receipt, receipt.revision != revision { return false }
        acknowledged = true
        if allowed, let receipt { accepted = expected.intersection(receipt.accepted) }
        return true
    }

    func awaits(_ token: String) -> Bool { !acknowledged && self.token == token }
}

// Keep each delegated event until a completed recovery of that same generation.
// A later ACK may claim one of the same events during the asynchronous rebuild.
@MainActor
struct DelegatedReminders {
    let defaults: UserDefaults
    private let key = "raceassistant.phone.delegated.events.v2"

    var entries: [String: String] {
        if let stored = defaults.dictionary(forKey: key) as? [String: String] { return stored }
        let legacy = Set(defaults.stringArray(forKey: key) ?? [])
        return Dictionary(uniqueKeysWithValues: legacy.map { ($0, "legacy") })
    }

    func retain(_ events: Set<UUID>, token: String) {
        var current = entries
        for event in events { current[event.uuidString] = token }
        defaults.set(current, forKey: key)
    }

    func complete(_ recovered: [String: String]) {
        let remaining = entries.filter { recovered[$0.key] != $0.value }
        if remaining.isEmpty {
            defaults.removeObject(forKey: key)
        } else {
            defaults.set(remaining, forKey: key)
        }
    }
}

final class PhoneWatchConnectivityManager: NSObject, ObservableObject {
    static let shared = PhoneWatchConnectivityManager()

    @Published private(set)
    var activationState: WCSessionActivationState = .notActivated

    @Published private(set)
    var isPaired = false

    @Published private(set)
    var isWatchAppInstalled = false

    @Published private(set)
    var isReachable = false

    @Published private(set)
    var watchNotificationsActive = false

    @Published private(set)
    var isWaitingForWatchSync = false

    @Published private(set) var lastSentAt: Date?
    @Published private(set) var lastAcknowledgedAt: Date?
    @Published private(set) var lastSentSchedule: WatchScheduleData?
    @Published private(set) var lastSyncError: String?
    @Published private(set) var watchPendingNotificationCount: Int?

    private var delivery: PhoneWatchDelivery?
    private var retryTask: Task<Void, Never>?
    @MainActor private var delegated: DelegatedReminders { DelegatedReminders(defaults: .standard) }

    @MainActor
    private func resetDelivery() {
        retryTask?.cancel()
        retryTask = nil
        delivery = nil
        // The new snapshot may select a different stage or clear the Watch. Restore
        // the previously delegated stage too, even after a phone process restart.
        let snapshot = delegated.entries
        let ids = Set(snapshot.keys.compactMap(UUID.init(uuidString:)))
        if !ids.isEmpty {
            do {
                // Entering test mode must restore delegated live reminders as well.
                var stages = try AppStores.current.live.get().mainContext.fetch(FetchDescriptor<Stage>())
                if let demo = AppStores.current.demo {
                    stages += try demo.mainContext.fetch(FetchDescriptor<Stage>())
                }
                let previous = stages.filter { stage in
                    stage.scheduleEvents.contains { ids.contains($0.notificationID) }
                }
                Task { @MainActor in
                    for stage in previous {
                        guard !Task.isCancelled,
                              await NotificationManager.shared.restoreFallback(for: stage) else { return }
                    }
                    guard !Task.isCancelled else { return }
                    self.delegated.complete(snapshot)
                }
            } catch {
                lastSyncError = "Не удалось восстановить резерв предыдущего этапа."
            }
        }
        watchNotificationsActive = false
        isWaitingForWatchSync = false
        watchPendingNotificationCount = nil
    }

    private override init() {
        super.init()

        guard WCSession.isSupported() else {
            return
        }

        WCSession.default.delegate = self
        WCSession.default.activate()

        refreshStatus()
    }

    // MARK: - Status

    func refreshStatus() {
        guard WCSession.isSupported() else {
            return
        }

        let session =
            WCSession.default

        DispatchQueue.main.async {
            self.activationState =
                session.activationState

            self.isPaired =
                session.isPaired

            self.isWatchAppInstalled =
                session.isWatchAppInstalled

            self.isReachable =
                session.isReachable

            if !session.isPaired ||
                !session.isWatchAppInstalled {

                self.resetDelivery()
            }
        }
    }

    // MARK: - Can Use Watch

    var canUseWatch: Bool {
        guard WCSession.isSupported() else {
            return false
        }

        let session =
            WCSession.default

        return
            session.activationState == .activated &&
            session.isPaired &&
            session.isWatchAppInstalled
    }

    // MARK: - Send Raw Schedule

    @MainActor
    private func send(schedule: WatchScheduleData, replying: Bool) -> [String: Any]? {
        resetDelivery()
        guard canUseWatch else { return nil }
        let session = WCSession.default
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            let data = try encoder.encode(schedule)
            let revision = try WatchRevision.next(in: .standard)
            let token = UUID().uuidString
            let now = Date()
            let payload: [String: Any] = [
                "schedule": data,
                "syncToken": token,
                "revision": try encoder.encode(revision),
                "sentAt": now.timeIntervalSince1970
            ]
            // The direct response must not depend on background context delivery.
            do {
                try session.updateApplicationContext(payload)
                lastSyncError = nil
            } catch {
                lastSyncError = "Не удалось обновить фоновый снимок Watch."
                guard replying || session.isReachable else { return nil }
            }
            delivery = PhoneWatchDelivery(token: token, revision: revision, expected: schedule.reminders(after: now))
            isWaitingForWatchSync = true
            lastSentAt = now
            lastSentSchedule = schedule
            if !replying && session.isReachable { session.sendMessage(payload, replyHandler: nil, errorHandler: nil) }
            retryTask = Task { @MainActor [weak self] in
                for delay in [8, 24] {
                    do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                    guard self?.delivery?.awaits(token) == true else { return }
                    self?.lastSyncError = "Нет подтверждения Watch. Резерв iPhone сохранён."
                    if session.isReachable {
                        session.sendMessage(payload, replyHandler: nil, errorHandler: nil)
                    }
                }
                // The latest context and phone fallback remain in place. Reachability
                // and explicit refresh send a new snapshot, invalidating late ACKs.
            }
            return payload
        } catch {
            lastSyncError = error.localizedDescription
            return nil
        }
    }

    @MainActor
    func sendPreferredStage() {
        _ = preferredPayload(replying: false)
    }

    @MainActor
    private func preferredPayload(replying: Bool) -> [String: Any]? {
        var result: [String: Any]?
        do {
            try Self.routePreferredStage(fetch: {
                #if DEBUG && targetEnvironment(simulator)
                if ProcessInfo.processInfo.environment["RA_UI_SYNC_PAIR"] == "1",
                   let fixture = Race_AssistantApp.upcomingFixture {
                    return try fixture.mainContext.fetch(FetchDescriptor<Stage>())
                }
                #endif
                return try AppModelContainer.shared.get().mainContext.fetch(FetchDescriptor<Stage>())
            }) { stage, stages in
                if let stage {
                    result = send(stage: stage, stages: stages, replying: replying)
                } else {
                    var empty = WatchScheduleData(championshipName: "", seasonYear: 0, stageName: "", circuitName: "", myRole: "", events: [])
                    empty.stageAvailable = false
                    result = send(schedule: empty, replying: replying)
                }
            }
        } catch {
            lastSyncError = "Не удалось прочитать расписание для Watch."
        }
        return result
    }

    // Only a successful read can invalidate the Watch cache.
    @MainActor
    static func routePreferredStage(fetch: () throws -> [Stage],
                                    deliver: (Stage?, [Stage]) -> Void) throws {
        let stages = try fetch()
        let now = Date()
        let nonempty = stages.filter {
            $0.season?.championship != nil && $0.isInterested &&
            (!$0.scheduleEvents.isEmpty || StewardRole.matches($0))
        }
        let upcoming = nonempty.filter { $0.endDate >= Calendar.current.startOfDay(for: now) }.sorted {
            if $0.participation == .official && $1.participation != .official { return true }
            if $1.participation == .official && $0.participation != .official { return false }
            return $0.startDate < $1.startDate
        }
        let stewardStage = SchedulePresentation.todayStages(nonempty, now: now).first {
            StewardRole.matches($0) && $0.stewardIncidents.contains { $0.status != .decided }
        }
        let stage = stewardStage ?? SchedulePresentation.workingStage(nonempty, now: now)
            ?? SchedulePresentation.todayStages(nonempty, now: now).first ?? upcoming.first
        deliver(stage, stages)
    }

    // MARK: - Send Stage

    @MainActor
    func send(stage requestedStage: Stage) {
        do {
            let stages = try AppModelContainer.shared.get().mainContext.fetch(FetchDescriptor<Stage>())
            _ = send(stage: requestedStage, stages: stages, replying: false)
        } catch {
            lastSyncError = "Не удалось прочитать расписание для Watch."
        }
    }

    @MainActor
    private func send(stage requestedStage: Stage, stages: [Stage], replying: Bool) -> [String: Any]? {
        guard requestedStage.season?.championship != nil, requestedStage.isInterested else {
            return preferredPayload(replying: replying)
        }
        let stage = StewardRole.matches(requestedStage) ? requestedStage :
            (SchedulePresentation.workingStage(stages.filter { !$0.scheduleEvents.isEmpty }, now: .now) ?? requestedStage)

        // Передаём на Watch всё расписание этапа,
        // а не только сегодняшний день.
        //
        // Завершённые вручную события
        // исключаем.

        let haltedRace = stage.scheduleEvents.first {
            $0.isRace && $0.status == "red_flag" && SchedulePresentation.relevant($0, stage: stage)
        }
        let hasPendingRedFlag = haltedRace != nil
        let events =
            (hasPendingRedFlag ? [] : stage.scheduleEvents)
                .filter {
                    $0.status == "scheduled" &&
                    SchedulePresentation.relevant($0, stage: stage)
                }
                .sorted {
                    $0.plannedStart <
                    $1.plannedStart
                }

        let watchEvents =
            events.map { event in

                let shouldNotify =
                    shouldWatchNotify(
                        event: event,
                        stage: stage
                    )

                return WatchScheduleItem(
                    id:
                        event.notificationID,

                    title:
                        event.title,

                    start:
                        event.plannedStart,

                    duration:
                        event.plannedDuration,

                    classes:
                        event.eventClasses
                            .compactMap {
                                $0.raceClass
                            }
                            .map {
                                $0.shortName.isEmpty
                                    ? $0.name
                                    : $0.shortName
                            }
                            .sorted(),

                    roles:
                        event.eventRoles
                            .compactMap {
                                $0.role
                            }
                            .map {
                                $0.shortName.isEmpty
                                    ? $0.name
                                    : $0.shortName
                            }
                            .sorted(),

                    isRace:
                        event.isRace,

                    groupTitle: SchedulePresentation.groupTitle(event),
                    official: event.officialSessionID != nil,

                    // Флаги теперь формируются
                    // из настроек всего этапа.

                    remind10Minutes:
                        shouldNotify
                        &&
                        stage.stageRemind10Minutes,

                    remind5Minutes:
                        shouldNotify
                        &&
                        stage.stageRemind5Minutes,

                    remind1Minute:
                        shouldNotify
                        &&
                        stage.stageRemind1Minute
                )
            }

        let championshipName =
            stage.season?
                .championship?
                .name
            ?? ""

        let seasonYear =
            stage.season?.year
            ?? 0

        let circuitName =
            stage.circuit?
                .name
            ?? ""

        let myRoleName = Self.watchRole(for: stage)

        var schedule =
            WatchScheduleData(
                championshipName:
                    championshipName,

                seasonYear:
                    seasonYear,

                stageName:
                    stage.name,

                circuitName:
                    circuitName,

                myRole:
                    myRoleName,

                events:
                    watchEvents,

                redFlagTitle:
                    haltedRace?.title
            )

        schedule.participationRawValue = stage.participation.rawValue
        schedule.publicationState = stage.publicationState.rawValue
        schedule.testing = stage.isTesting
        schedule.preliminary = stage.scheduleUpdatedAt == nil && stage.testInfo?.preliminary == true
        schedule.displayZoneID = RaceZone.zone(stage).identifier
        schedule.stageAvailable = true
        schedule.stewardMode = StewardRole.matches(stage)
        schedule.stewardIncidents = StewardRole.watchIncidents(stage)
        let payload = send(schedule: schedule, replying: replying)
        Task { @MainActor in
            await NotificationManager.shared.rescheduleNotifications(for: stage)
        }
        return payload
    }

    // MARK: - Watch Notification Filtering

    @MainActor
    private func shouldWatchNotify(event: ScheduleEvent, stage: Stage) -> Bool {
        NotificationManager.shared.shouldNotify(for: event, stage: stage)
    }

    @MainActor
    static func watchRole(for stage: Stage) -> String {
        if let role = stage.myRole {
            return role.shortName.isEmpty ? role.name : role.shortName
        }
        // Older watches treat every nonempty official value as a specialization.
        switch stage.participation {
        case .official, .unspecified: return ""
        case .spectator, .athlete: return stage.participation.title
        }
    }

    // MARK: - Watch Acknowledgement

    @MainActor
    func owns(_ reminder: WatchReminder) -> Bool {
        delivery?.accepted.contains(reminder) == true
    }

    @MainActor
    private func handleAcknowledgement(token: String, allowed: Bool, data: Data?) async {
        let receipt = data.flatMap { try? JSONDecoder().decode(WatchReceipt.self, from: $0) }
        guard data == nil || receipt != nil else { return }
        guard var current = delivery, current.confirm(token: token, allowed: allowed, receipt: receipt) else { return }
        delivery = current
        retryTask?.cancel()
        retryTask = nil
        lastAcknowledgedAt = Date()
        isWaitingForWatchSync = false
        let accepted = current.accepted
        watchPendingNotificationCount = accepted.count
        watchNotificationsActive = !accepted.isEmpty
        let missing = current.expected.subtracting(accepted).filter { $0.fireSecond > Date().timeIntervalSince1970 }
        lastSyncError = missing.isEmpty ? nil : "Watch не подтвердил напоминания: \(missing.count). Резерв iPhone сохранён."
        guard !accepted.isEmpty else { return }
        delegated.retain(Set(accepted.map(\.event)), token: token)
        let center = UNUserNotificationCenter.current()
        let requests = await center.pendingNotificationRequests()
        guard delivery?.token == token else { return }
        let identifiers = requests.compactMap { request -> String? in
            guard let trigger = request.trigger as? UNCalendarNotificationTrigger else { return nil }
            return accepted.contains { $0.phoneID == request.identifier && $0.matches(trigger.nextTriggerDate()) }
                ? request.identifier : nil
        }
        center.removePendingNotificationRequests(withIdentifiers: identifiers)
    }
}


// MARK: - WCSessionDelegate

extension PhoneWatchConnectivityManager:
    WCSessionDelegate {

    func session(
        _ session: WCSession,
        activationDidCompleteWith activationState:
            WCSessionActivationState,
        error: Error?
    ) {
        DispatchQueue.main.async {
            self.activationState =
                activationState

            self.isPaired =
                session.isPaired

            self.isWatchAppInstalled =
                session.isWatchAppInstalled

            self.isReachable =
                session.isReachable

            if !session.isPaired ||
                !session.isWatchAppInstalled {

                self.resetDelivery()
            }
        }

        if activationState == .activated {
            Task { @MainActor in self.sendPreferredStage() }
        }
        if let error {
            print(
                "iPhone WatchConnectivity activation error: \(error)"
            )
        } else {
            print(
                "iPhone WatchConnectivity activated: \(activationState.rawValue)"
            )
        }
    }

    // Direct requests use the same token, revision, retry and ACK as background delivery.
    // A read/transport failure must not look like a successful empty selection.
    func session(_ session: WCSession, didReceiveMessage message: [String: Any],
                 replyHandler: @escaping ([String: Any]) -> Void) {
        guard message["requestSchedule"] as? Bool == true else {
            replyHandler(["error": "unsupported"])
            return
        }
        Task { @MainActor in
            replyHandler(self.preferredPayload(replying: true) ?? ["error": "unavailable"])
        }
    }

    // MARK: - Instant Acknowledgement

    func session(
        _ session: WCSession,
        didReceiveMessage message:
            [String: Any]
    ) {
        if message["requestSchedule"] as? Bool == true {
            Task { @MainActor in self.sendPreferredStage() }
            return
        }
        guard let token =
            message[
                "scheduleAcknowledged"
            ] as? String
        else {
            return
        }

        let allowed = message["notificationsAllowed"] as? Bool ?? false
        let data = message["receipt"] as? Data
        Task { @MainActor in
            await self.handleAcknowledgement(token: token, allowed: allowed, data: data)
        }
    }

    // MARK: - Background Acknowledgement

    func session(
        _ session: WCSession,
        didReceiveUserInfo userInfo:
            [String: Any]
    ) {
        guard let token =
            userInfo[
                "scheduleAcknowledged"
            ] as? String
        else {
            return
        }

        let allowed = userInfo["notificationsAllowed"] as? Bool ?? false
        let data = userInfo["receipt"] as? Data
        Task { @MainActor in
            await self.handleAcknowledgement(token: token, allowed: allowed, data: data)
        }
    }

    func sessionReachabilityDidChange(
        _ session: WCSession
    ) {
        refreshStatus()
        if session.isReachable { Task { @MainActor in self.sendPreferredStage() } }
    }

    func sessionWatchStateDidChange(
        _ session: WCSession
    ) {
        refreshStatus()
        Task { @MainActor in self.sendPreferredStage() }
    }

    func sessionDidBecomeInactive(
        _ session: WCSession
    ) {
        refreshStatus()
    }

    func sessionDidDeactivate(
        _ session: WCSession
    ) {
        refreshStatus()

        session.activate()
    }
}
