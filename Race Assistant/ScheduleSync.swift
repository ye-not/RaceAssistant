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
    var state: ScheduleIndex.Item.State?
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
                        previous: [UUID: Date], keepDates: Bool = false) throws -> Self {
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
        result.state = nil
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
        if keepDates || old?.day == next.day { return result }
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
    static let shared = ScheduleSync(report: .shared)
    @Published private(set) var busy = Set<PersistentIdentifier>()
    @Published private(set) var status = [PersistentIdentifier: String]()
    private var attempted = [PersistentIdentifier: Date]()
    var editors = [UUID: PersistentIdentifier]()

    private var previews = [UUID: (stage: PersistentIdentifier, publication: UUID)]()

    func beginPreview(_ token: UUID, stage: Stage, publication: UUID) {
        previews[token] = (stage.persistentModelID, publication)
    }

    func endPreview(_ token: UUID) {
        if previews.removeValue(forKey: token) != nil { checkedIndex = nil }
    }

    private func previewing(_ stage: Stage?, publication: UUID) -> Bool {
        previews.values.contains { $0.publication == publication || $0.stage == stage?.persistentModelID }
    }

    func reconcile(_ stage: Stage, version: OfficialSchedule) async {
        let marker = "schedule.reminders." + version.id.uuidString
        let token = version.versionId.uuidString + stage.publicationState.rawValue
        guard defaults.string(forKey: marker) != token else { return }
        let snapshot = stage.officialSnapshot
        if await NotificationManager.shared.restoreFallback(for: stage), snapshot == stage.officialSnapshot {
            defaults.set(token, forKey: marker)
        }
    }
    private let defaults: UserDefaults
    private let report: ServerStatus?
    init(defaults: UserDefaults = .standard, report: ServerStatus? = nil) {
        self.defaults = defaults
        self.report = report
    }

    func last(_ stage: Stage) -> Date? {
        guard let data = stage.officialSnapshot,
              let value = try? JSONDecoder().decode(OfficialSchedule.self, from: data) else { return nil }
        return defaults.object(forKey: "schedule.checked." + value.versionId.uuidString) as? Date ?? stage.scheduleUpdatedAt
    }

    @Published private(set) var discoveryMessage: String?
    @Published private(set) var discovering = false
    private var cache: (URL, String, ScheduleIndex)?
    // A concurrent refresh may see 410 after the index request has started.
    private var invalidatedDuringDiscovery = Set<UUID>()
    private var checkedIndex: Date?
    private weak var checkedContext: ModelContext?
    @Published private(set) var suggestions = [PersistentIdentifier: UUID]()

    private func live(_ context: ModelContext) -> Bool {
        guard AppStores.current.demo == nil else { return false }
        return self !== Self.shared || (try? AppStores.current.live.get().mainContext) === context
    }

    func activate(_ context: ModelContext) async {
        guard AppStores.current.demo == nil, !discovering else { return }
        RemovalJournal.retry(context)
        let bound = FetchDescriptor<Stage>(predicate: #Predicate { $0.officialSnapshot != nil })
        for stage in (try? context.fetch(bound)) ?? [] {
            guard live(context), !Task.isCancelled else { return }
            if let data = stage.officialSnapshot, let version = try? JSONDecoder().decode(OfficialSchedule.self, from: data) {
                if let warning = stage.publicationWarning { status[stage.persistentModelID] = warning }
                await reconcile(stage, version: version)
            }
        }
        if let base = ContentAPI.endpoint(""), await discover(context, base: base, manual: false) { return }
        await legacyRefresh(context)
    }

    private func legacyRefresh(_ context: ModelContext) async {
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
        guard live(context), let base = base ?? ContentAPI.endpoint(""), let data = stage.officialSnapshot, !busy.contains(key), !editors.values.contains(key),
              stage.modelContext === context else { return }
        if !manual, let date = attempted[key], (0..<300).contains(Date().timeIntervalSince(date)) { return }
        attempted[key] = .now
        busy.insert(key)
        defer { busy.remove(key) }
        do {
            let old = try JSONDecoder().decode(OfficialSchedule.self, from: data)
            let next = try await detail(old.id, previous: old, bound: stage, snapshot: data, context: context, base: base, session: session)
            try Task.checkCancellation()
            guard live(context), stage.modelContext === context, stage.officialSnapshot == data, !stage.isDeleted else { return }
            guard !editors.values.contains(key) else {
                attempted[key] = nil
                return
            }
            try await commit(next, to: stage, context: context)
        } catch is CancellationError {
            attempted[key] = nil
        } catch let error as URLError where error.code == .cancelled {
            attempted[key] = nil
        } catch {
            if live(context), stage.modelContext === context, !stage.isDeleted, stage.officialSnapshot == data {
                status[key] = Self.message(error)
            }
        }
    }

    // Only the binding that initiated the request may consume a late 410.
    private func detail(_ id: UUID, previous: OfficialSchedule?, bound: Stage?, snapshot: Data?,
                        context: ModelContext, base: URL, session: URLSession) async throws -> OfficialSchedule {
        do {
            return try await OfficialSchedule.fetch(from: base, id: id, previous: previous, session: session)
        } catch let failure as OfficialSchedule.Failure {
            let state: ScheduleIndex.Item.State
            switch failure {
            case .cancelled: state = .cancelled
            case .withdrawn: state = .withdrawn
            case .suspended: state = .suspended
            default: throw failure
            }
            try Task.checkCancellation()
            if discovering { invalidatedDuringDiscovery.insert(id) }
            cache = nil
            checkedIndex = nil
            guard let bound else { throw failure }
            guard live(context), bound.modelContext === context, !bound.isDeleted, !context.hasChanges,
                  previous?.id == id, bound.officialSnapshot == snapshot,
                  !editors.values.contains(bound.persistentModelID),
                  try owner(id, in: context) === bound else { throw OfficialSchedule.Failure.conflict }
            try await transition(bound, to: state, context: context)
            throw failure
        }
    }

    private func owner(_ id: UUID, in context: ModelContext) throws -> Stage? {
        let query = FetchDescriptor<Stage>(predicate: #Predicate { $0.officialSnapshot != nil })
        let matches = try context.fetch(query).filter {
            try JSONDecoder().decode(OfficialSchedule.self, from: $0.officialSnapshot ?? Data()).id == id
        }
        guard matches.count <= 1 else { throw OfficialSchedule.Failure.conflict }
        return matches.first
    }

    @discardableResult
    func discover(_ context: ModelContext, base: URL, manual: Bool = true, session: URLSession = .shared, restoring: UUID? = nil, restoringKey: String? = nil) async -> Bool {
        guard !discovering, live(context) else { return true }
        if !manual, checkedContext === context, let date = checkedIndex, cache?.0 == base,
           (0..<300).contains(Date().timeIntervalSince(date)) { return true }
        discovering = true
        report?.begin(.schedules)
        var problem: String?
        defer {
            report?.finish(.schedules, error: problem, cancelled: Task.isCancelled || !live(context))
            if !invalidatedDuringDiscovery.isEmpty {
                cache = nil
                checkedIndex = nil
                invalidatedDuringDiscovery.removeAll()
            }
            discovering = false
        }
        do {
            var request = URLRequest(url: base.appending(path: "v2/schedules"),
                                     cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
            if let cache, cache.0 == base { request.setValue(cache.1, forHTTPHeaderField: "If-None-Match") }
            let (bytes, response) = try await ScheduleTransport.load(request, session: session, limit: 2_000_000)
            guard let http = response as? HTTPURLResponse else { throw OfficialSchedule.Failure.unavailable }
            if http.statusCode == 404 {
                discoveryMessage = String(localized: "Сервер поддерживает только обновление связанных расписаний")
                problem = discoveryMessage
                return false
            }
            let index: ScheduleIndex
            if http.statusCode == 304, let cache, cache.0 == base {
                index = cache.2
            } else {
                guard http.statusCode == 200 else { throw OfficialSchedule.Failure.unavailable }
                index = try ScheduleIndex.decode(bytes)
                cache = http.value(forHTTPHeaderField: "ETag").map { (base, $0, index) }
            }
            try Task.checkCancellation()
            guard live(context) else { return true }
            checkedContext = context
            suggestions.removeAll()
            var skipped = 0
            var failure: String?
            let restoreID = restoring ?? index.items.first(where: { restoringKey != nil && $0.identity?.stageID == restoringKey })?.id
            if (restoring != nil || restoringKey != nil),
               !index.items.contains(where: { $0.id == restoreID && $0.state == .active && $0.identity != nil }) {
                discoveryMessage = String(localized: "Восстановление недоступно. Нужна активная публикация с подтверждёнными ключами.")
                problem = discoveryMessage
                return true
            }
            for item in index.items where restoreID == nil || restoreID == item.id {
                try Task.checkCancellation()
                guard live(context) else { return true }
                if invalidatedDuringDiscovery.contains(item.id) { continue }
                do { try await connect(item, restoring: restoreID != nil, index: index, context: context, base: base, session: session) }
                catch OfficialSchedule.Failure.conflict { skipped += 1 }
                catch { failure = Self.message(error) }
            }
            try Task.checkCancellation()
            checkedIndex = failure == nil && skipped == 0 ? .now : nil
            discoveryMessage = failure ?? (skipped == 0 ? String(localized: "Проверка расписаний завершена") :
                String(localized: "Без привязки или обновления: \(skipped). Проверьте справочники и локальные изменения."))
            if failure != nil || skipped > 0 { problem = discoveryMessage }
        } catch {
            problem = Self.message(error)
            checkedIndex = nil
            if !Task.isCancelled { discoveryMessage = Self.message(error) }
        }
        return true
    }

    private func connect(_ item: ScheduleIndex.Item, restoring: Bool, index: ScheduleIndex, context: ModelContext, base: URL, session: URLSession) async throws {
        func binding() throws -> Stage? { try owner(item.id, in: context) }
        func excluded() throws -> Bool {
            try RemovalJournal.exclusions(context).contains {
                $0.publicationID == item.id || ($0.stageKey != nil && $0.stageKey == item.identity?.stageID)
            }
        }
        guard try excluded() == restoring else { return }
        let bound = try binding()
        let identity = item.identity
        // A withdrawal with no local stage needs neither reference data nor user action.
        if bound == nil, item.state == .withdrawn {
            guard let stageID = identity?.stageID else { return }
            let query = FetchDescriptor<Stage>(predicate: #Predicate { $0.contentID == stageID })
            guard try context.fetchCount(query) > 0 else { return }
        }
        // An existing receipt is stronger evidence than a legacy catalog link.
        func verifyOwner() throws {
            guard let bound, let identity else { return }
            if let key = bound.contentID, key != identity.stageID { throw OfficialSchedule.Failure.conflict }
            if let key = bound.season?.championship?.contentID, key != identity.seriesID { throw OfficialSchedule.Failure.conflict }
            if let key = bound.circuit?.contentID, key != identity.circuitID { throw OfficialSchedule.Failure.conflict }
            guard !(try context.fetch(FetchDescriptor<Stage>())).contains(where: {
                $0 !== bound && $0.contentID == identity.stageID
            }) else { throw OfficialSchedule.Failure.conflict }
        }
        let target = try (bound == nil ? identity : nil).map { try ScheduleIndex.resolve($0, context: context, index: index, restoring: restoring) }
        let current = bound ?? target?.stage
        if bound == nil, previewing(current, publication: item.id) { return }
        if let current {
            let key = current.persistentModelID
            guard !editors.values.contains(key), !busy.contains(key) else { throw OfficialSchedule.Failure.conflict }
            if bound == nil && current.officialSnapshot != nil { throw OfficialSchedule.Failure.conflict }
            if bound == nil && !ScheduleIndex.trusted(current) && item.state != .active {
                status[key] = nil
                return
            }
            if item.state != .active {
                if bound != nil { try await transition(current, to: item.state, context: context) }
                status[key] = item.state == .withdrawn ? String(localized: "Публикация отозвана. Данные сохранены") :
                    String(localized: "Мероприятие отменено. Данные сохранены")
                return
            }
            try verifyOwner()
            if bound == nil && !ScheduleIndex.trusted(current) {
                suggestions[key] = item.id
                status[key] = String(localized: "Найдена публикация. Подтвердите соответствие этапу")
                throw OfficialSchedule.Failure.conflict
            }
            if let data = current.officialSnapshot {
                let previous = try JSONDecoder().decode(OfficialSchedule.self, from: data)
                if previous.versionId == item.versionId && previous.version == item.version {
                    try await transition(current, to: .active, context: context)
                    status[key] = String(localized: "Расписание актуально")
                    defaults.set(Date(), forKey: "schedule.checked." + previous.versionId.uuidString)
                    if ScheduleReceipt.read(data) != nil { await reconcile(current, version: previous) }
                    return
                }
            } else if !current.scheduleEvents.isEmpty || current.scheduleUpdatedAt != nil {
                status[key] = Self.message(OfficialSchedule.Failure.conflict)
                throw OfficialSchedule.Failure.conflict
            }
            busy.insert(key)
        }
        let key = current?.persistentModelID
        defer { if let key { busy.remove(key) } }
        guard item.state == .active else { return }
        guard current != nil || target != nil else { throw OfficialSchedule.Failure.conflict }
        let data = current?.officialSnapshot
        let old = try data.map { try JSONDecoder().decode(OfficialSchedule.self, from: $0) }
        let next = try await detail(item.id, previous: old, bound: bound, snapshot: data, context: context, base: base, session: session)
        try Task.checkCancellation()
        guard live(context), !context.hasChanges, next.versionId == item.versionId,
              next.version == item.version, try binding() === bound, try excluded() == restoring else { throw OfficialSchedule.Failure.conflict }
        try verifyOwner()
        if bound == nil, previewing(current, publication: item.id) { return }
        if bound == nil, let identity {
            let checked = try ScheduleIndex.resolve(identity, context: context, index: index, restoring: restoring)
            guard checked.stage === target?.stage, checked.season === target?.season, checked.circuit === target?.circuit
            else { throw OfficialSchedule.Failure.conflict }
        }
        let stage: Stage
        if let current {
            guard current.modelContext === context, !current.isDeleted, current.officialSnapshot == data,
                  !editors.values.contains(current.persistentModelID),
                  old != nil || (current.scheduleEvents.isEmpty && current.scheduleUpdatedAt == nil)
            else { throw OfficialSchedule.Failure.conflict }
            if old == nil && !Self.safeDates(current, next) {
                suggestions[current.persistentModelID] = item.id
                status[current.persistentModelID] = String(localized: "Даты различаются. Подтвердите расписание")
                throw OfficialSchedule.Failure.conflict
            }
            stage = current
        } else {
            guard let target, let identity else { throw OfficialSchedule.Failure.conflict }
            let format = DateFormatter()
            format.locale = Locale(identifier: "en_US_POSIX")
            format.calendar = Calendar(identifier: .gregorian)
            format.dateFormat = "yyyy-MM-dd"
            guard let date = format.date(from: next.day) else { throw OfficialSchedule.Failure.invalid }
            stage = Stage(name: next.stage, startDate: date, endDate: date, season: target.season, circuit: target.circuit)
            stage.contentID = identity.stageID
            context.insert(stage)
        }
        try await commit(next, to: stage, context: context, inserting: current == nil,
                         restoredKey: restoring ? identity?.stageID : nil)
    }

    static func safeDates(_ stage: Stage, _ next: OfficialSchedule) -> Bool {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.dateFormat = "yyyy-MM-dd"
        let from = f.string(from: stage.startDate), to = f.string(from: stage.endDate)
        if from <= next.day && next.day <= to { return true }
        guard let key = ScheduleIndex.token(stage.persistentModelID),
              let original = UserDefaults.standard.dictionary(forKey: "schedule.seed.dates")?[key] as? [Date],
              original == [stage.startDate, stage.endDate], stage.raceWeekend == nil, from == to else { return false }
        return true
    }

    func transition(_ stage: Stage, to state: ScheduleIndex.Item.State, context: ModelContext) async throws {
        guard live(context), stage.modelContext === context, !stage.isDeleted, !context.hasChanges,
              let data = stage.officialSnapshot else { throw OfficialSchedule.Failure.conflict }
        let version = try JSONDecoder().decode(OfficialSchedule.self, from: data)
        if stage.publicationState != state {
            var receipt = ScheduleReceipt.read(data) ?? ScheduleReceipt(received: stage.scheduleUpdatedAt ?? .now,
                changes: [], cancelled: [:], cancelledStart: [:])
            receipt.state = state
            stage.officialSnapshot = try receipt.encode(with: version)
            do { try context.save() } catch { context.rollback(); throw error }
            report?.changed()
            defaults.removeObject(forKey: "schedule.reminders." + version.id.uuidString)
            if self === Self.shared { PhoneWatchConnectivityManager.shared.sendPreferredStage() }
        }
        status[stage.persistentModelID] = stage.publicationWarning
        await reconcile(stage, version: version)
    }

    func commit(_ next: OfficialSchedule, to stage: Stage, context: ModelContext, inserting: Bool = false,
                keepDates: Bool = false, restoredKey: String? = nil) async throws {
        let key = stage.persistentModelID
        let old = try stage.officialSnapshot.map { try JSONDecoder().decode(OfficialSchedule.self, from: $0) }
        let changed: Bool
        do {
            guard live(context), !editors.values.contains(key), !stage.isDeleted else { throw OfficialSchedule.Failure.conflict }
            changed = try next.apply(to: stage, context: context, inserting: inserting, keepDates: keepDates) {
                for record in try RemovalJournal.exclusions(context) where
                    record.publicationID == next.id || (restoredKey != nil && record.stageKey == restoredKey) {
                    context.delete(record)
                }
                if let old, stage.name == old.stage { stage.name = next.stage }
            }
        } catch {
            if inserting { context.rollback() }
            throw error
        }
        if changed { report?.changed() }
        if !changed { try await transition(stage, to: .active, context: context) }
        defaults.set(Date(), forKey: "schedule.checked." + next.versionId.uuidString)
        status[stage.persistentModelID] = changed ? String(localized: "Расписание обновлено") : String(localized: "Расписание актуально")
        if changed {
            if self === Self.shared { PhoneWatchConnectivityManager.shared.sendPreferredStage() }
            await reconcile(stage, version: next)
        }
    }

    func confirm(_ preview: OfficialSchedule, stage: Stage, context: ModelContext, base: URL,
                 session: URLSession = .shared, previewToken: UUID? = nil) async throws -> OfficialSchedule? {
        func stillOpen() -> Bool {
            guard let previewToken else { return true }
            return previews[previewToken]?.stage == stage.persistentModelID && previews[previewToken]?.publication == preview.id
        }
        let key = stage.persistentModelID
        guard stillOpen(), !busy.contains(key), !editors.values.contains(key), stage.officialSnapshot == nil else { throw OfficialSchedule.Failure.conflict }
        busy.insert(key)
        defer { busy.remove(key) }
        let latest = try await OfficialSchedule.fetch(from: base, id: preview.id, session: session)
        try Task.checkCancellation()
        guard stillOpen(), live(context), stage.modelContext === context, !stage.isDeleted, stage.officialSnapshot == nil,
              !editors.values.contains(key) else { throw OfficialSchedule.Failure.conflict }
        guard latest == preview else { return latest }
        try await commit(latest, to: stage, context: context, keepDates: !Self.safeDates(stage, latest))
        return nil
    }

    static func message(_ error: Error) -> String {
        switch error {
        case URLError.secureConnectionFailed, URLError.serverCertificateUntrusted, URLError.serverCertificateHasBadDate,
             URLError.serverCertificateHasUnknownRoot, URLError.serverCertificateNotYetValid:
            String(localized: "Не удалось установить защищённое соединение. Данные сохранены")
        case URLError.networkConnectionLost: String(localized: "Соединение прервано. Данные сохранены")
        case OfficialSchedule.Failure.suspended: String(localized: "Статус расписания уточняется. Официальные напоминания приостановлены")
        case OfficialSchedule.Failure.withdrawn: String(localized: "Публикация отозвана. Данные сохранены")
        case OfficialSchedule.Failure.cancelled: String(localized: "Мероприятие отменено. Данные сохранены")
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

struct ScheduleIndexStatus: View {
    @Environment(\.modelContext) private var context
    @ObservedObject private var sync = ScheduleSync.shared
    @Query private var removals: [LocalRemoval]
    let base: URL?

    var body: some View {
        Section {
            if let base {
                Button {
                    Task { await sync.discover(context, base: base) }
                } label: {
                    Label("Проверить расписания", systemImage: "arrow.triangle.2.circlepath")
                }.disabled(sync.discovering)
            }
            ForEach(removals.filter { $0.publicationID != nil || $0.stageKey != nil }) { entry in
                Button("Восстановить этап «\(entry.title)»") {
                    let id = entry.publicationID, key = entry.stageKey
                    if let base { Task { await sync.discover(context, base: base, restoring: id, restoringKey: key) } }
                }.disabled(sync.discovering || base == nil)
            }
            if base == nil && removals.contains(where: { $0.publicationID != nil || $0.stageKey != nil }) {
                Text("Для восстановления этапа нужен доступ к серверу расписаний.")
            }
            if base != nil && OfficialContent.shared.refreshFailed {
                Text("Не удалось обновить официальные ссылки. Данные сохранены.").font(.footnote)
            }
            if sync.discovering { ProgressView("Проверяем расписания…") }
            else if let message = sync.discoveryMessage { Text(message).font(.footnote) }
        }
    }
}

extension Stage {
    var publicationState: ScheduleIndex.Item.State { ScheduleReceipt.read(officialSnapshot)?.state ?? .active }
    var publicationWarning: String? {
        switch publicationState {
        case .active: nil
        case .cancelled: String(localized: "Мероприятие отменено")
        case .suspended: String(localized: "Статус расписания уточняется")
        case .withdrawn: String(localized: "Публикация отозвана")
        }
    }
    var publicationTitle: String { publicationWarning.map { $0 + " · " + name } ?? name }
}
