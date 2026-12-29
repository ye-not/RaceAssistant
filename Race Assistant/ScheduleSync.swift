import Combine
import Foundation
import SwiftData
import SwiftUI

// Only written locally, never decoded from an HTTP response. Existing readers
// ignore the extra top-level key in the stored v2 document.
struct ScheduleReceipt: Codable {
    struct Value: Codable, Equatable {
        let day, zone: String
        var row: OfficialSchedule.Row

        init(_ value: OfficialSchedule.Row, _ schedule: OfficialSchedule) {
            day = schedule.day
            zone = schedule.zone
            row = value
            row.classes.sort()
            row.roles.sort()
        }

        var text: String {
            let kind = switch row.kind {
            case "race": String(localized: "Гонка")
            case "other": String(localized: "Другое")
            default: row.kind
            }
            return [row.title, day, row.start + "–" + row.end, zone,
                    String(localized: "\(row.minutes) мин"), kind, row.venue,
                    row.classes.joined(separator: ", "), row.roles.joined(separator: ", ")]
                .filter { !$0.isEmpty }.joined(separator: " · ")
        }
    }

    struct Change: Codable, Identifiable {
        let id: UUID
        let before, after: Value?
        var restored = false
    }
    var received: Date
    var changes: [Change]
    var cancelled: [UUID: OfficialSchedule.Row]
    var cancelledStart: [UUID: Date]

    static func read(_ data: Data?) -> Self? {
        struct Stored: Decodable { let receipt: ScheduleReceipt }
        guard let data else { return nil }
        return try? JSONDecoder().decode(Stored.self, from: data).receipt
    }

    func encode(with schedule: OfficialSchedule) throws -> Data {
        let encoder = JSONEncoder()
        guard var object = try JSONSerialization.jsonObject(with: encoder.encode(schedule)) as? [String: Any] else { throw OfficialSchedule.Failure.invalid }
        object["receipt"] = try JSONSerialization.jsonObject(with: encoder.encode(self))
        return try JSONSerialization.data(withJSONObject: object)
    }

    @MainActor
    static func prepare(_ next: OfficialSchedule, old: OfficialSchedule?, stage: Stage,
                        previous: [UUID: Date]) throws -> Self {
        var result = read(stage.officialSnapshot) ?? Self(received: .now, changes: [], cancelled: [:], cancelledStart: [:])
        let prior = Dictionary(uniqueKeysWithValues: (old?.rows ?? []).map { ($0.id, $0) })
        let current = Dictionary(uniqueKeysWithValues: next.rows.map { ($0.id, $0) })
        var changes = [Change]()
        if let old {
            for row in old.rows where current[row.id] == nil {
                changes.append(Change(id: row.id, before: Value(row, old), after: nil))
                result.cancelled[row.id] = row
                result.cancelledStart[row.id] = previous[row.id]
            }
            for row in next.rows {
                let before = prior[row.id].map { Value($0, old) }
                let after = Value(row, next)
                if before != after {
                    changes.append(Change(id: row.id, before: before, after: after,
                                          restored: result.cancelled[row.id] != nil))
                }
            }
        }
        result.changes = changes
        result.received = .now
        // v2 describes one day, never infer an entire multi-day weekend.
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.calendar = Calendar(identifier: .gregorian)
        format.dateFormat = "yyyy-MM-dd"
        if let old, old.zone != next.zone, let local = stage.scheduleTimeZoneIdentifier,
           local != old.zone && local != next.zone { throw OfficialSchedule.Failure.conflict }
        if old?.zone != next.zone || stage.scheduleTimeZoneIdentifier == nil {
            stage.scheduleTimeZoneIdentifier = next.zone
        }
        if old?.day == next.day { return result }
        if let date = format.date(from: next.day), format.string(from: date) == next.day {
            let from = format.string(from: stage.startDate)
            let to = format.string(from: stage.endDate)
            if from == to && (old == nil || from == old?.day) && stage.raceWeekend == nil {
                if from != next.day { stage.startDate = date; stage.endDate = date }
            } else if next.day < from || next.day > to {
                throw OfficialSchedule.Failure.conflict
            }
        } else { throw OfficialSchedule.Failure.invalid }
        return result
    }
}

@MainActor
final class ScheduleSync: ObservableObject {
    static let shared = ScheduleSync()
    @Published private(set) var busy = Set<PersistentIdentifier>()
    @Published private(set) var status = [PersistentIdentifier: String]()
    private var attempted = [PersistentIdentifier: Date]()
    var editors = [UUID: PersistentIdentifier]()

    func reconcile(_ stage: Stage, version: OfficialSchedule) async {
        let marker = "schedule.reminders." + version.id.uuidString
        guard defaults.string(forKey: marker) != version.versionId.uuidString else { return }
        let snapshot = stage.officialSnapshot
        if await NotificationManager.shared.restoreFallback(for: stage), snapshot == stage.officialSnapshot {
            defaults.set(version.versionId.uuidString, forKey: marker)
        }
    }
    private let defaults: UserDefaults
    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    func last(_ stage: Stage) -> Date? {
        guard let data = stage.officialSnapshot,
              let value = try? JSONDecoder().decode(OfficialSchedule.self, from: data) else { return nil }
        return defaults.object(forKey: "schedule.checked." + value.versionId.uuidString) as? Date ?? stage.scheduleUpdatedAt
    }

    func activate(_ context: ModelContext) async {
        let query = FetchDescriptor<Stage>(predicate: #Predicate { $0.officialSnapshot != nil })
        guard let stages = try? context.fetch(query) else { return }
        for stage in stages {
            guard !Task.isCancelled else { return }
            if let data = stage.officialSnapshot, ScheduleReceipt.read(data) != nil,
               let value = try? JSONDecoder().decode(OfficialSchedule.self, from: data) {
                await reconcile(stage, version: value)
            }
            await refresh(stage, context: context, manual: false)
        }
    }

    func refresh(_ stage: Stage, context: ModelContext, manual: Bool,
                 base: URL? = nil, session: URLSession = .shared) async {
        let key = stage.persistentModelID
        guard let base = base ?? ContentAPI.endpoint(""), let data = stage.officialSnapshot, !busy.contains(key), !editors.values.contains(key),
              stage.modelContext === context else { return }
        if !manual, let date = attempted[key], (0..<300).contains(Date().timeIntervalSince(date)) { return }
        attempted[key] = .now
        busy.insert(key)
        defer { busy.remove(key) }
        do {
            let old = try JSONDecoder().decode(OfficialSchedule.self, from: data)
            let next = try await OfficialSchedule.fetch(from: base, id: old.id, previous: old, session: session)
            try Task.checkCancellation()
            guard stage.modelContext === context, stage.officialSnapshot == data, !stage.isDeleted else { return }
            guard !editors.values.contains(key) else {
                attempted[key] = nil
                return
            }
            let changed = try next.apply(to: stage, context: context)
            defaults.set(Date(), forKey: "schedule.checked." + next.versionId.uuidString)
            status[key] = changed ? String(localized: "Расписание обновлено") : String(localized: "Расписание актуально")
            if changed {
                PhoneWatchConnectivityManager.shared.sendPreferredStage()
                await reconcile(stage, version: next)
            }
        } catch is CancellationError {
            attempted[key] = nil
        } catch let error as URLError where error.code == .cancelled {
            attempted[key] = nil
        } catch {
            status[key] = Self.message(error)
        }
    }

    static func message(_ error: Error) -> String {
        switch error {
        case OfficialSchedule.Failure.conflict: String(localized: "Проверьте локальные изменения и привязку этапа")
        case URLError.notConnectedToInternet: String(localized: "Нет интернета. Показана сохранённая версия")
        case URLError.timedOut, URLError.cannotConnectToHost, URLError.cannotFindHost: String(localized: "Сервер не отвечает. Данные сохранены")
        default: String(localized: "Не удалось проверить расписание. Данные сохранены")
        }
    }
}

// A form may hold unsaved @State even while SwiftData has no pending changes.
private struct ScheduleEditor: ViewModifier {
    let stage: Stage?
    @State private var token = UUID()

    func body(content: Content) -> some View {
        content.onAppear { ScheduleSync.shared.editors[token] = stage?.persistentModelID }
            .onDisappear { ScheduleSync.shared.editors[token] = nil }
    }
}

extension View {
    func editingSchedule(_ stage: Stage?) -> some View {
        modifier(ScheduleEditor(stage: stage))
    }
}
