import Foundation
import SwiftData
import UserNotifications

@Model
final class PersonalPlan {
    var planID: UUID = UUID()
    var title: String
    var start: Date
    var end: Date?
    var place = ""
    var note = ""
    var remind = false
    @Relationship(deleteRule: .nullify, inverse: \Stage.plans)
    var stage: Stage?

    init(title: String = "", start: Date = .now) {
        self.title = title
        self.start = start
    }

    var valid: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && (end.map { $0 > start } ?? true)
    }

    func covers(_ day: Date, calendar: Calendar = .current) -> Bool {
        guard let interval = calendar.dateInterval(of: .day, for: day) else { return false }
        return start < interval.end && (start >= interval.start || (end ?? start) > interval.start)
    }

    var reminderID: String { "raceassistant-plan-" + planID.uuidString }
}

extension NotificationManager {
    @MainActor
    static func planRequest(_ plan: PersonalPlan, now: Date) -> UNNotificationRequest? {
        guard plan.remind, plan.start > now else { return nil }
        let content = UNMutableNotificationContent()
        content.title = "Личный план"
        content.body = plan.title
        content.sound = .default
        let trigger = UNCalendarNotificationTrigger(dateMatching: triggerComponents(for: plan.start), repeats: false)
        return UNNotificationRequest(identifier: plan.reminderID, content: content, trigger: trigger)
    }

    @MainActor
    func updatePlan(_ plan: PersonalPlan) async -> Bool {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [plan.reminderID])
        guard let request = Self.planRequest(plan, now: .now) else { return true }
        do {
            try await center.add(request)
            return true
        } catch { return false }
    }
}
