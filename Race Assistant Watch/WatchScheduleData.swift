import Foundation

struct WatchStewardTask: Codable, Identifiable {
    let id: UUID
    let title: String
    let due: Date?
}

struct WatchStewardIncident: Codable, Identifiable {
    let id: UUID
    let title: String
    let occurredAt: Date
    let status: String
    let description: String
    let raceClass: String
    let driverNumbers: String
    let tasks: [WatchStewardTask]
}

struct WatchScheduleItem: Codable, Identifiable {
    let id: UUID
    let title: String
    let start: Date
    let duration: Int
    let classes: [String]
    let roles: [String]

    // Optional keeps decoding compatible with a schedule payload
    // that was sent by the previous iPhone build.
    let isRace: Bool?
    var groupTitle: String? = nil
    var official: Bool? = nil

    let remind10Minutes: Bool
    let remind5Minutes: Bool
    let remind1Minute: Bool
}

struct WatchScheduleData: Codable {
    let championshipName: String
    let seasonYear: Int
    let stageName: String
    let circuitName: String
    let myRole: String
    let events: [WatchScheduleItem]
    var publicationState: String? = nil
    var publicationWarning: String? {
        switch publicationState {
        case "cancelled": String(localized: "Мероприятие отменено")
        case "suspended": String(localized: "Статус расписания уточняется")
        case "withdrawn": String(localized: "Публикация отозвана")
        default: nil
        }
    }
    func allowsReminder(_ event: WatchScheduleItem) -> Bool {
        event.official != true || publicationState == nil || publicationState == "active"
    }
    var testing: Bool? = nil
    var preliminary: Bool? = nil
    var displayZoneID: String? = nil
    var redFlagTitle: String? = nil
    var participationRawValue: String? = nil

    var roleLabel: String {
        participationRawValue == "official" && myRole.isEmpty ? "Судья / Official" : myRole
    }

    func includes(_ event: WatchScheduleItem) -> Bool {
        let role = myRole.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !role.isEmpty, participationRawValue == nil || participationRawValue == "official" else {
            return true // iPhone has already selected these events.
        }
        if role.caseInsensitiveCompare("SC") == .orderedSame && event.isRace == true { return true }
        return event.roles.contains {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(role) == .orderedSame
        }
    }

    var stageAvailable: Bool? = nil
    var stewardMode: Bool? = nil
    var stewardIncidents: [WatchStewardIncident]? = nil
}

// Shared by the iPhone and Watch targets. All countdown rounding lives here.
enum RaceClock {
    static func countdown(until date: Date, now: Date) -> String {
        let seconds = max(0, Int(ceil(date.timeIntervalSince(now))))
        if seconds <= 60 { return "\(seconds) сек" }
        if seconds <= 120 {
            let rounded = ((seconds + 9) / 10) * 10
            return "\(rounded / 60) мин \(String(format: "%02d", rounded % 60)) сек"
        }
        return duration(minutes: (seconds + 59) / 60)
    }

    static func duration(minutes: Int) -> String {
        if minutes < 60 { return "\(minutes) мин" }
        let hours = minutes / 60
        let remainder = minutes % 60
        return remainder == 0 ? "\(hours) ч" : "\(hours) ч \(remainder) мин"
    }

    static func time(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ru_RU")
        formatter.dateFormat = Calendar.current.component(.second, from: date) == 0
            ? "HH:mm" : "HH:mm:ss"
        return formatter.string(from: date)
    }
}

// WCSession payload keys stay additive so older decoders can still read the snapshot.
struct WatchRevision: Codable, Equatable {
    let source: UUID
    let sequence: Int

    static func next(in defaults: UserDefaults) throws -> WatchRevision {
        let key = "raceassistant.phone.outbound.revision.v2"
        let previous = try defaults.data(forKey: key).map { try JSONDecoder().decode(Self.self, from: $0) }
        guard (previous?.sequence ?? 0) < Int.max else { throw CocoaError(.coderInvalidValue) }
        let revision = Self(source: previous?.source ?? UUID(), sequence: (previous?.sequence ?? 0) + 1)
        defaults.set(try JSONEncoder().encode(revision), forKey: key)
        return revision
    }
}

// Only pre-event reminders can be delegated. The start signal stays on iPhone.
struct WatchReminder: Codable, Hashable {
    let event: UUID
    let minutes: Int
    let fireSecond: TimeInterval

    init(event: UUID, start: Date, minutes: Int) {
        self.event = event
        self.minutes = minutes
        fireSecond = start.timeIntervalSince1970.rounded(.down) - Double(minutes) * 60
    }

    var phoneID: String { "raceassistant-\(event.uuidString)-\(minutes)" }
    var watchID: String { "raceassistant-watch-\(event.uuidString)-\(minutes)" }

    func matches(_ trigger: Date?) -> Bool {
        trigger?.timeIntervalSince1970.rounded(.down) == fireSecond
    }
}

extension WatchScheduleData {
    func reminders(after now: Date) -> Set<WatchReminder> {
        var result = Set<WatchReminder>()
        for item in events where allowsReminder(item) {
            for (offset, enabled) in [(10, item.remind10Minutes), (5, item.remind5Minutes), (1, item.remind1Minute)] where enabled {
                let key = WatchReminder(event: item.id, start: item.start, minutes: offset)
                if key.fireSecond > now.timeIntervalSince1970 { result.insert(key) }
            }
        }
        return result
    }
}

struct WatchReceipt: Codable {
    let revision: WatchRevision
    let accepted: Set<WatchReminder>
}
