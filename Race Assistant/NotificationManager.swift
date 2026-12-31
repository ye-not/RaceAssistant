import Foundation
import UserNotifications
import SwiftData

final class NotificationManager: NSObject {
    static let shared = NotificationManager()

    private let categoryIdentifier =
        "RACE_ASSISTANT_EVENT"

    private let acknowledgeActionIdentifier =
        "RACE_ASSISTANT_ACKNOWLEDGE"

    private override init() {
        super.init()

        let center =
            UNUserNotificationCenter.current()

        center.delegate = self

        registerNotificationCategories()
    }

    // MARK: - Permission

    func requestPermission() async {
        do {
            let granted =
                try await UNUserNotificationCenter
                    .current()
                    .requestAuthorization(
                        options: [
                            .alert,
                            .sound,
                            .badge
                        ]
                    )

            print(
                "iPhone notification permission: \(granted)"
            )

            if granted {
                registerNotificationCategories()
            }

        } catch {
            print(
                "Ошибка запроса разрешения уведомлений: \(error)"
            )
        }
    }

    // MARK: - Categories

    private func registerNotificationCategories() {
        let acknowledgeAction =
            UNNotificationAction(
                identifier:
                    acknowledgeActionIdentifier,
                title:
                    "ПРИНЯТО",
                options: []
            )

        let eventCategory =
            UNNotificationCategory(
                identifier:
                    categoryIdentifier,
                actions: [
                    acknowledgeAction
                ],
                intentIdentifiers: [],
                options: []
            )

        UNUserNotificationCenter.current()
            .setNotificationCategories([
                eventCategory
            ])
    }

    // MARK: - Schedule One Event

    @MainActor
    static func triggerComponents(for date: Date) -> DateComponents {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar.dateComponents([.timeZone, .year, .month, .day, .hour, .minute, .second], from: date)
    }

    @MainActor
    func scheduleNotifications(
        for event: ScheduleEvent
    ) async {
        let eventID = event.notificationID
        let center =
            UNUserNotificationCenter.current()

        // Всегда сначала удаляем
        // старые уведомления события.

        center.removePendingNotificationRequests(
            withIdentifiers:
                allIdentifiers(
                    for: event.notificationID
                )
        )

        let start = event.plannedStart
        let watch = PhoneWatchConnectivityManager.shared
        guard let stage = event.stage else { return }
        let offsets = futureOffsets(for: event, now: .now)
        var requests: [UNNotificationRequest] = []
        for minutesBefore in offsets {
            if minutesBefore != 0 && watch.owns(WatchReminder(event: eventID, start: start, minutes: minutesBefore)) { continue }

            guard let notificationDate =
                Calendar.current.date(
                    byAdding: .minute,
                    value: -minutesBefore,
                    to: event.plannedStart
                )
            else {
                continue
            }

            guard notificationDate > Date()
            else {
                continue
            }

            let content =
                UNMutableNotificationContent()

            content.title = minutesBefore == 0 ? "Начало заезда: \(event.title)" : title(minutesBefore: minutesBefore)

            content.body = minutesBefore == 0
                ? [stage.season?.championship?.name, stage.circuit?.name]
                    .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
                : body(for: event)

            content.sound =
                .default

            content.interruptionLevel = minutesBefore == 0 ? .active : .timeSensitive

            content.categoryIdentifier =
                categoryIdentifier

            content.userInfo = [
                "eventID":
                    event.notificationID.uuidString,
                "minutesBefore":
                    minutesBefore
            ]

            let components = Self.triggerComponents(for: notificationDate)

            let trigger =
                UNCalendarNotificationTrigger(
                    dateMatching:
                        components,
                    repeats:
                        false
                )

            let request =
                UNNotificationRequest(
                    identifier:
                        identifier(
                            for: event.notificationID,
                            minutesBefore:
                                minutesBefore
                        ),
                    content:
                        content,
                    trigger:
                        trigger
                )

            requests.append(request)
        }
        let stageID = stage.persistentModelID
        for request in requests {
            if queuedStages[stageID] != nil || stage.isDeleted || stage.modelContext == nil || event.modelContext == nil || event.isDeleted || (event.officialSessionID != nil && stage.publicationState != .active) {
                center.removePendingNotificationRequests(withIdentifiers: requests.map(\.identifier))
                return
            }
            do {
                guard let fire = (request.trigger as? UNCalendarNotificationTrigger)?.nextTriggerDate(), fire > Date() else { continue }
                try await center.add(request)
                if queuedStages[stageID] != nil || stage.isDeleted || stage.modelContext == nil || event.modelContext == nil || event.isDeleted || (event.officialSessionID != nil && stage.publicationState != .active) {
                    center.removePendingNotificationRequests(withIdentifiers: requests.map(\.identifier))
                    return
                }
                if let minutesBefore = request.content.userInfo["minutesBefore"] as? Int,
                   minutesBefore != 0,
                   watch.owns(WatchReminder(event: eventID, start: start, minutes: minutesBefore)) {
                    center.removePendingNotificationRequests(
                        withIdentifiers: [request.identifier]
                    )
                }

                print(
                    "iPhone notification created: \(request.identifier)"
                )

            } catch {
                failedSchedules.insert(stageID)
                print(
                    "Ошибка создания iPhone notification: \(error)"
                )
            }
        }
    }

    @MainActor private var queuedStages: [PersistentIdentifier: Stage] = [:]
    @MainActor private var schedulingStages: Set<PersistentIdentifier> = []

    @MainActor private var failedSchedules: Set<PersistentIdentifier> = []
    @MainActor private var recoveryWaiters: [PersistentIdentifier: [CheckedContinuation<Bool, Never>]] = [:]

    // A normal request can join a queued rebuild and return immediately. The
    // persistent handoff journal must instead wait for the queue to drain.
    @MainActor
    func restoreFallback(for stage: Stage) async -> Bool {
        let id = stage.persistentModelID
        if schedulingStages.contains(id) {
            queuedStages[id] = stage
            return await withCheckedContinuation { waiter in
                recoveryWaiters[id, default: []].append(waiter)
            }
        }
        return await drainSchedule(for: stage)
    }

    // MARK: - Reschedule Stage

    @MainActor
    func rescheduleNotifications(for stage: Stage) async {
        let id = stage.persistentModelID
        queuedStages[id] = stage
        guard !schedulingStages.contains(id) else { return }
        _ = await drainSchedule(for: stage)
    }

    @MainActor
    private func drainSchedule(for stage: Stage) async -> Bool {
        let id = stage.persistentModelID
        queuedStages[id] = stage
        schedulingStages.insert(id)
        while let latest = queuedStages.removeValue(forKey: id) {
            failedSchedules.remove(id)
            await rebuildNotifications(for: latest)
        }
        schedulingStages.remove(id)
        let success = failedSchedules.remove(id) == nil
        for waiter in recoveryWaiters.removeValue(forKey: id) ?? [] {
            waiter.resume(returning: success)
        }
        return success
    }

    @MainActor
    private func rebuildNotifications(for stage: Stage) async {
        guard stage.modelContext != nil, !stage.isDeleted else { return }

        // Сначала полностью очищаем
        // старые уведомления этапа.

        for event in stage.scheduleEvents {
            removeNotifications(
                for: event
            )
        }

        // Пока судьёй не объявлено новое время, старые напоминания этого этапа недостоверны.
        guard !stage.scheduleEvents.contains(where: { $0.isRace && $0.status == "red_flag" }) else { return }

        // Режим "Не уведомлять".
        // После очистки больше
        // ничего создавать не надо.

        guard stage.notificationMode != .none || spectatorStartEnabledForStage(stage)
        else {

            print(
                "iPhone stage notifications disabled"
            )

            return
        }

        let offsets =
            reminderOffsets(
                for: stage
            )

        guard !offsets.isEmpty || spectatorStartEnabledForStage(stage)
        else {

            print(
                "iPhone stage notifications disabled: no reminder intervals selected"
            )

            return
        }

        let futureEvents =
            stage.scheduleEvents
                .filter {
                    $0.status == "scheduled" && $0.plannedStart > Date()
                }
                .sorted {
                    $0.plannedStart <
                    $1.plannedStart
                }

        for event in futureEvents {
            guard stage.modelContext != nil, !stage.isDeleted, stage.scheduleEvents.contains(where: { $0 === event }) else { continue }
            await scheduleNotifications(
                for: event
            )
        }

        print(
            "iPhone notifications rescheduled as fallback"
        )
    }

    @MainActor
    func futureOffsets(for event: ScheduleEvent, now: Date) -> [Int] {
        guard let stage = event.stage, event.status == "scheduled",
              event.officialSessionID == nil || stage.publicationState == .active,
              !stage.scheduleEvents.contains(where: { $0.isRace && $0.status == "red_flag" })
        else { return [] }
        let start = spectatorStartEnabled(for: event, stage: stage) ? [0] : []
        let reminders = shouldNotify(for: event, stage: stage) ? reminderOffsets(for: stage) : []
        return (start + reminders).filter { event.plannedStart.addingTimeInterval(-Double($0 * 60)) > now }
    }

    // MARK: - Notification Filtering

    @MainActor
    func shouldNotify(for event: ScheduleEvent, stage: Stage) -> Bool {
        if event.officialSessionID != nil && stage.publicationState != .active { return false }
        switch stage.notificationMode {
        case .none: return false
        case .all: return true
        case .myRole:
            guard stage.isInterested else { return false }
            return SchedulePresentation.relevant(event, stage: stage)
        }
    }

    // MARK: - Start of subscribed sporting activities

    @MainActor
    private func spectatorStartEnabledForStage(_ stage: Stage) -> Bool {
        stage.explicitParticipation != .unspecified
    }

    @MainActor
    func spectatorStartEnabled(for event: ScheduleEvent, stage: Stage?) -> Bool {
        guard let stage, spectatorStartEnabledForStage(stage), event.status == "scheduled",
              event.officialSessionID == nil || stage.publicationState == .active else { return false }
        let title = event.title.lowercased()
        guard event.isRace || title.contains("квалификац") || title.contains("qualif") else { return false }

        if stage.participation == .official || stage.participation == .athlete {
            return SchedulePresentation.relevant(event, stage: stage)
        }
        if stage.participation == .spectator {
            let chosen = stage.participationClasses
            if chosen.isEmpty { return true }
            return event.eventClasses.contains { link in
                guard let raceClass = link.raceClass else { return false }
                return chosen.contains { $0 === raceClass }
            }
        }
        return true
    }

    // MARK: - Remove

    func removeNotifications(
        for event: ScheduleEvent
    ) {

        removeNotifications(id: event.notificationID)
    }

    func removeNotifications(id: UUID) {
        let center = UNUserNotificationCenter.current()
        let identifiers = allIdentifiers(for: id)

        center.removePendingNotificationRequests(
            withIdentifiers:
                identifiers
        )

        center.removeDeliveredNotifications(
            withIdentifiers:
                identifiers
        )
    }

    // MARK: - Stage Reminder Offsets

    private func reminderOffsets(
        for stage: Stage
    ) -> [Int] {

        var offsets: [Int] = []

        if stage.stageRemind10Minutes {
            offsets.append(10)
        }

        if stage.stageRemind5Minutes {
            offsets.append(5)
        }

        if stage.stageRemind1Minute {
            offsets.append(1)
        }

        return offsets
    }

    // MARK: - Identifiers

    private func identifier(
        for id: UUID,
        minutesBefore: Int
    ) -> String {

        return
            "raceassistant-\(id.uuidString)-\(minutesBefore)"
    }

    private func allIdentifiers(
        for id: UUID
    ) -> [String] {

        [10, 5, 1, 0].map {
            identifier(
                for: id,
                minutesBefore: $0
            )
        }
    }

    // MARK: - Notification Title

    private func title(
        minutesBefore: Int
    ) -> String {

        switch minutesBefore {

        case 1:
            return "Через 1 минуту"

        case 5:
            return "Через 5 минут"

        case 10:
            return "Через 10 минут"

        default:
            return "Предстоящее событие"
        }
    }

    // MARK: - Notification Body

    private func body(
        for event: ScheduleEvent
    ) -> String {

        var parts: [String] = []

        parts.append(
            event.title
        )

        let classes =
            event.eventClasses
                .compactMap {
                    $0.raceClass
                }
                .map {
                    $0.shortName.isEmpty
                        ? $0.name
                        : $0.shortName
                }
                .sorted()

        if !classes.isEmpty {
            parts.append(
                classes.joined(
                    separator: ", "
                )
            )
        }

        return parts.joined(
            separator: " · "
        )
    }
}


// MARK: - UNUserNotificationCenterDelegate

extension NotificationManager:
    UNUserNotificationCenterDelegate {

    // MARK: Foreground Notification

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler:
            @escaping (
                UNNotificationPresentationOptions
            ) -> Void
    ) {

        completionHandler([
            .banner,
            .list,
            .sound
        ])
    }

    // MARK: Notification Action

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler:
            @escaping () -> Void
    ) {

        switch response.actionIdentifier {

        case acknowledgeActionIdentifier:

            let identifier =
                response.notification
                    .request
                    .identifier

            center.removeDeliveredNotifications(
                withIdentifiers: [
                    identifier
                ]
            )

            print(
                "Notification acknowledged: \(identifier)"
            )

        case UNNotificationDefaultActionIdentifier:
            if let value = response.notification.request.content.userInfo["stewardIncidentID"] as? String,
               let id = UUID(uuidString: value) {
                Task { @MainActor in StewardNotificationRouter.shared.request = StewardOpenRequest(id: id) }
            }
            print(
                "Notification opened"
            )

        default:
            break
        }

        completionHandler()
    }
}
