import Foundation
import SwiftData

struct OfficialSchedule: Codable, Equatable {
    struct Row: Codable, Equatable {
        let id: UUID
        let title, start, end: String
        let next_day: Bool
        let minutes: Int
        var roles: [String] = []
        var classes: [String] = []
        var kind = "other"
        var venue = ""
        var isPublic = true

        func validateAudience() throws {
            func clean(_ code: String) -> Bool {
                (1...64).contains(code.unicodeScalars.count)
                    && code == code.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            guard isPublic, clean(kind), venue.unicodeScalars.count <= 160,
                  roles.allSatisfy(clean), classes.allSatisfy(clean),
                  Set(roles).count == roles.count, Set(classes).count == classes.count
            else { throw Failure.invalid }
        }

        @MainActor
        func matches(_ event: ScheduleEvent) -> Bool {
            let linkedRoles = event.eventRoles.compactMap { $0.role?.shortName }
            let linkedClasses = event.eventClasses.compactMap { $0.raceClass?.shortName }
            return event.isRace == (kind == "race")
                && linkedRoles.count == event.eventRoles.count && linkedRoles.sorted() == roles.sorted()
                && linkedClasses.count == event.eventClasses.count && linkedClasses.sorted() == classes.sorted()
        }
    }
    let schemaVersion, version: Int
    let id, versionId: UUID
    let series, stage, day, zone: String
    let rows: [Row]

    enum Failure: Error { case invalid, conflict, stale, unavailable, withdrawn, cancelled, suspended }

    struct Delta: Codable {
        let added, changed, cancelled: [UUID]
    }

    struct Header: Decodable {
        let changed: Bool
        let changes: Delta
    }

    static func decode(_ data: Data, id: UUID, previous: Self?) throws -> Self {
        let value = try JSONDecoder().decode(Self.self, from: data)
        let header = try JSONDecoder().decode(Header.self, from: data)
        guard value.id == id, previous == nil || previous?.id == id else { throw Failure.invalid }
        _ = try value.validated()
        _ = try previous?.validated()
        let old = Dictionary(uniqueKeysWithValues: (previous?.rows ?? []).map { ($0.id, $0) })
        let latest = Dictionary(uniqueKeysWithValues: value.rows.map { ($0.id, $0) })
        let a = Set(old.keys), b = Set(latest.keys)
        let updated = a.intersection(b).filter {
            old[$0] != latest[$0] || previous?.day != value.day || previous?.zone != value.zone
        }
        let delta = header.changes
        func matches(_ ids: [UUID], _ expected: Set<UUID>) -> Bool {
            ids.count == expected.count && Set(ids) == expected
        }
        guard matches(delta.added, b.subtracting(a)), matches(delta.cancelled, a.subtracting(b)),
              matches(delta.changed, updated), header.changed == (previous?.versionId != value.versionId),
              header.changed ? value.version > (previous?.version ?? 0) : value == previous
        else { throw Failure.invalid }
        return value
    }

    func validated() throws -> [UUID: Date] {
        let zero = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!
        guard id != zero, versionId != zero, schemaVersion == 2, version > 0, let tz = TimeZone(identifier: zone),
              !series.isEmpty, !stage.isEmpty, !rows.isEmpty else { throw Failure.invalid }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = tz
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.calendar = calendar
        format.timeZone = tz
        format.dateFormat = "yyyy-MM-dd HH:mm:ss"
        var starts = [UUID: Date]()
        for row in rows {
            try row.validateAudience()
            let input = day + " " + row.start
            guard row.id != zero, starts[row.id] == nil, !row.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  (1...3000).contains(row.minutes), let start = format.date(from: input),
                  format.string(from: start) == input,
                  let finishDay = calendar.date(byAdding: .day, value: row.next_day ? 1 : 0, to: start)
            else { throw Failure.invalid }
            let end = start.addingTimeInterval(Double(row.minutes * 60))
            guard calendar.isDate(end, inSameDayAs: finishDay),
                  format.string(from: end).suffix(8) == row.end else { throw Failure.invalid }
            for instant in [start, end] {
                let midnight = calendar.startOfDay(for: instant).addingTimeInterval(-1)
                let clock = calendar.dateComponents([.hour, .minute, .second], from: instant)
                let early = calendar.nextDate(after: midnight, matching: clock, matchingPolicy: .strict, repeatedTimePolicy: .first)
                let late = calendar.nextDate(after: midnight, matching: clock, matchingPolicy: .strict, repeatedTimePolicy: .last)
                guard early == instant, late == instant else { throw Failure.invalid }
            }
            starts[row.id] = start
        }
        return starts
    }

    static func fetch(from endpoint: URL, id: UUID, previous: Self? = nil, session: URLSession = .shared) async throws -> Self {
        var url = endpoint.appendingPathComponent("v2/schedules").appendingPathComponent(id.uuidString.lowercased())
        if let since = previous?.versionId { url.append(queryItems: [URLQueryItem(name: "since", value: since.uuidString)]) }
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
        let (data, response) = try await ScheduleTransport.load(request, session: session, limit: 4_000_000)
        if (response as? HTTPURLResponse)?.statusCode == 410 {
            struct Reason: Decodable { let error: String }
            let code = try? JSONDecoder().decode(Reason.self, from: data).error
            if code == "withdrawn" { throw Failure.withdrawn }
            if code == "cancelled" { throw Failure.cancelled }
            throw Failure.suspended
        }
        if (response as? HTTPURLResponse)?.statusCode == 409 { throw Failure.conflict }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Failure.unavailable }
        return try decode(data, id: id, previous: previous)
    }

    // Manual selection or a validated stable identity. No matching on mutable text.
    @MainActor @discardableResult
    func apply(to target: Stage, context: ModelContext, inserting: Bool = false, keepDates: Bool = false, beforeSave: () throws -> Void = {}) throws -> Bool {
        guard (inserting || !context.hasChanges), target.modelContext === context else { throw Failure.conflict }
        let starts = try validated()
        let old = try target.officialSnapshot.map { try JSONDecoder().decode(Self.self, from: $0) }
        let previous = try old?.validated() ?? [:]
        // A schedule can only be bound to one stage. Fail closed if an
        // existing binding cannot be read, rather than duplicating sessions.
        let bound = FetchDescriptor<Stage>(predicate: #Predicate { $0.officialSnapshot != nil })
        for other in try context.fetch(bound) where other !== target {
            guard let data = other.officialSnapshot,
                  try JSONDecoder().decode(Self.self, from: data).id != id
            else { throw Failure.conflict }
        }
        if let old {
            guard old.id == id else { throw Failure.conflict }
            if self == old { return false }
            guard version > old.version, versionId != old.versionId else { throw Failure.stale }
        }
        // An imported legacy schedule has no reliable session identity. Never
        // bind by title or time, even when only one candidate seems plausible.
        if old == nil {
            guard target.scheduleEvents.allSatisfy({ $0.officialSessionID == nil }),
                  target.scheduleUpdatedAt == nil || target.scheduleEvents.isEmpty
            else { throw Failure.conflict }
        }
        let catalog = try Catalog(rows: rows + (old?.rows ?? []), context: context)
        var known = [UUID: ScheduleEvent]()
        for event in target.scheduleEvents {
            guard let key = event.officialSessionID else { continue }
            guard known.updateValue(event, forKey: key) == nil else { throw Failure.conflict }
        }
        let incoming = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
        for row in old?.rows ?? [] {
            guard let event = known[row.id], event.title == row.title, row.matches(event),
                  event.plannedStart == previous[row.id], event.plannedDuration == row.minutes
            else { throw Failure.conflict }
            if event.isRace && (event.status == "red_flag" || event.safetyCarPeriods.contains(where: \.isActive)) {
                guard incoming[row.id] == row, old?.day == day, old?.zone == zone else { throw Failure.conflict }
            }
        }
        do {
            var receipt = try ScheduleReceipt.prepare(self, old: old, stage: target, previous: previous, keepDates: keepDates)
            for row in rows {
                guard let start = starts[row.id] else { throw Failure.invalid }
                if let event = known[row.id] {
                    if previous[row.id] == nil {
                        let baseline = receipt.cancelled[row.id] ?? row
                        guard event.status == "officialCancelled", event.title == baseline.title, baseline.matches(event),
                              event.plannedStart == (receipt.cancelledStart[row.id] ?? start),
                              event.plannedDuration == baseline.minutes
                        else { throw Failure.conflict }
                        receipt.cancelled[row.id] = nil
                        receipt.cancelledStart[row.id] = nil
                        event.status = "scheduled"
                    }
                    if !row.matches(event) { try catalog.assign(row, to: event, in: context) }
                    event.title = row.title
                    event.plannedStart = start
                    event.plannedDuration = row.minutes
                } else {
                    guard !target.scheduleEvents.contains(where: {
                        $0.officialSessionID == nil && ($0.title == row.title || $0.plannedStart == start)
                    }) else { throw Failure.conflict }
                    let event = ScheduleEvent(title: row.title, plannedStart: start, plannedDuration: row.minutes, stage: target)
                    event.officialSessionID = row.id
                    context.insert(event)
                    try catalog.assign(row, to: event, in: context)
                }
            }
            for (key, event) in known where starts[key] == nil && event.status == "scheduled" {
                event.status = "officialCancelled"
            }
            target.officialSnapshot = try receipt.encode(with: self)
            target.scheduleUpdatedAt = .now
            try beforeSave()
            try context.save()
            return true
        } catch {
            context.rollback()
            throw error
        }
    }
}

// Previously saved v2 snapshots omitted all five sports fields. Reject explicit
// null or malformed values instead of silently treating them as legacy defaults.
extension OfficialSchedule.Row {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(id: c.decode(UUID.self, forKey: .id),
                      title: c.decode(String.self, forKey: .title),
                      start: c.decode(String.self, forKey: .start),
                      end: c.decode(String.self, forKey: .end),
                      next_day: c.decode(Bool.self, forKey: .next_day),
                      minutes: c.decode(Int.self, forKey: .minutes))
        if c.contains(.roles) { roles = try c.decode([String].self, forKey: .roles) }
        if c.contains(.classes) { classes = try c.decode([String].self, forKey: .classes) }
        if c.contains(.kind) { kind = try c.decode(String.self, forKey: .kind) }
        if c.contains(.venue) { venue = try c.decode(String.self, forKey: .venue) }
        if c.contains(.isPublic) { isPublic = try c.decode(Bool.self, forKey: .isPublic) }
    }
}

extension OfficialSchedule {
    @MainActor
    private struct Catalog {
        let roles: [String: Role]
        let classes: [String: RaceClass]

        init(rows: [Row], context: ModelContext) throws {
            func unique<T>(_ keys: Set<String>, _ items: [T], by code: KeyPath<T, String>) throws -> [String: T] {
                let grouped = Dictionary(grouping: items, by: { $0[keyPath: code] })
                var result: [String: T] = [:]
                for key in keys {
                    guard let values = grouped[key], values.count == 1 else { throw Failure.conflict }
                    result[key] = values[0]
                }
                return result
            }
            roles = try unique(Set(rows.flatMap(\.roles)), context.fetch(FetchDescriptor<Role>()), by: \.shortName)
            classes = try unique(Set(rows.flatMap(\.classes)), context.fetch(FetchDescriptor<RaceClass>()), by: \.shortName)
        }

        func assign(_ row: Row, to event: ScheduleEvent, in context: ModelContext) throws {
            event.isRace = row.kind == "race"
            for link in event.eventRoles { link.scheduleEvent = nil; context.delete(link) }
            for link in event.eventClasses { link.scheduleEvent = nil; context.delete(link) }
            for code in row.roles {
                guard let role = roles[code] else { throw Failure.conflict }
                context.insert(EventRole(scheduleEvent: event, role: role))
            }
            for code in row.classes {
                guard let value = classes[code] else { throw Failure.conflict }
                context.insert(EventClass(scheduleEvent: event, raceClass: value))
            }
        }
    }

    /// The saved snapshot is the receipt. Replaying a publication cannot emit
    /// another summary, and a failed save never produces a success message.
    @MainActor
    func applyWithSummary(to target: Stage, context: ModelContext) throws -> [String] {
        let old = try target.officialSnapshot.map { try JSONDecoder().decode(Self.self, from: $0) }
        let previous = try old?.validated() ?? [:]
        let upcoming = try validated()
        func recipients() -> Set<UUID> {
            SchedulePresentation.changeRecipients(target.scheduleEvents.compactMap {
                guard $0.officialSessionID != nil else { return nil }
                return ($0, target, [.audience])
            })
        }
        let before = recipients()
        guard try apply(to: target, context: context), let old else { return [] }
        let after = recipients()
        let from = Dictionary(uniqueKeysWithValues: old.rows.map { ($0.id, $0) })
        let to = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
        var lines: [String] = []
        for id in Set(from.keys).union(to.keys).sorted(by: { $0.uuidString < $1.uuidString }) {
            let was = from[id] != nil && before.contains(id)
            let now = to[id] != nil && after.contains(id)
            guard was || now else { continue }
            if let a = from[id], let b = to[id] {
                var reasons: [String] = []
                if previous[id] != upcoming[id] || old.zone != zone {
                    reasons.append("\(day) \(b.start) \(zone)")
                }
                if a.minutes != b.minutes { reasons.append("\(b.minutes) мин") }
                if a.venue != b.venue { reasons.append(b.venue.isEmpty ? "место не указано" : b.venue) }
                if was != now { reasons.append(now ? "теперь для вас" : "больше не для вас") }
                if !reasons.isEmpty { lines.append("\(b.title) · " + reasons.joined(separator: ", ")) }
            } else if let b = to[id] {
                lines.append("Добавлено: \(b.title) · \(b.start)")
            } else if let a = from[id] {
                lines.append("Отменено: \(a.title)")
            }
        }
        return lines
    }
}

enum ScheduleTransport {
    static func allowed(_ url: URL) -> Bool {
        guard url.user == nil, url.password == nil, url.fragment == nil,
              let host = url.host, !host.isEmpty else { return false }
        #if DEBUG && targetEnvironment(simulator)
        if url.scheme == "http" && host == "127.0.0.1" { return true }
        #endif
        guard let base = ContentAPI.endpoint(""), url.scheme == "https",
              base.scheme == "https", host == base.host, url.port == base.port else { return false }
        let prefix = base.appending(path: "v2/schedules").path
        return url.path == prefix || (url.deletingLastPathComponent().path == prefix &&
            UUID(uuidString: url.lastPathComponent) != nil)
    }

    static func load(_ request: URLRequest, session: URLSession, limit: Int) async throws -> (Data, URLResponse) {
        guard let url = request.url, allowed(url) else { throw URLError(.unsupportedURL) }
        let custom = session !== URLSession.shared
        let client = custom ? ContentAPI.makeSession(protocols: session.configuration.protocolClasses) : ContentAPI.session
        defer { if custom { client.invalidateAndCancel() } }
        let (stream, response) = try await client.bytes(for: request, delegate: NoUpdateRedirect())
        var complete = false
        defer { if !complete { stream.task.cancel() } }
        guard response.url == url, let http = response as? HTTPURLResponse,
              !(300...399).contains(http.statusCode) || http.statusCode == 304 else {
            throw URLError(.badServerResponse)
        }
        do {
            guard response.expectedContentLength <= limit else { throw URLError(.dataLengthExceedsMaximum) }
            var data = Data()
            for try await byte in stream {
                guard data.count < limit else { throw URLError(.dataLengthExceedsMaximum) }
                data.append(byte)
            }
            complete = true
            return (data, response)
        } catch where http.statusCode == 410 {
            // The status is authoritative even when the reason cannot be read.
            try Task.checkCancellation()
            return (Data(), response)
        }
    }
}
