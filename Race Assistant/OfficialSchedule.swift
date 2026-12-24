import Foundation
import SwiftData

struct OfficialSchedule: Codable, Equatable {
    struct Row: Codable, Equatable {
        let id: UUID
        let title, start, end: String
        let next_day: Bool
        let minutes: Int
    }
    let schemaVersion, version: Int
    let id, versionId: UUID
    let series, stage, day, zone: String
    let rows: [Row]

    enum Failure: Error { case invalid, conflict, stale, unavailable }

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
        let (data, response) = try await session.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Failure.unavailable }
        return try decode(data, id: id, previous: previous)
    }

    // Only an explicitly selected stage is eligible. No matching on mutable text.
    @MainActor @discardableResult
    func apply(to target: Stage, context: ModelContext, beforeSave: () throws -> Void = {}) throws -> Bool {
        guard !context.hasChanges, target.modelContext === context else { throw Failure.conflict }
        let starts = try validated()
        let old = try target.officialSnapshot.map { try JSONDecoder().decode(Self.self, from: $0) }
        let previous = try old?.validated() ?? [:]
        if let old {
            guard old.id == id else { throw Failure.conflict }
            if self == old { return false }
            guard version > old.version, versionId != old.versionId else { throw Failure.stale }
        }
        var known = [UUID: ScheduleEvent]()
        for event in target.scheduleEvents {
            guard let key = event.officialSessionID else { continue }
            guard known.updateValue(event, forKey: key) == nil else { throw Failure.conflict }
        }
        for row in old?.rows ?? [] {
            guard let event = known[row.id], event.title == row.title,
                  event.plannedStart == previous[row.id], event.plannedDuration == row.minutes
            else { throw Failure.conflict }
        }
        let encoded = try JSONEncoder().encode(self)
        do {
            for row in rows {
                guard let start = starts[row.id] else { throw Failure.invalid }
                if let event = known[row.id] {
                    if previous[row.id] == nil {
                        guard event.status == "officialCancelled", event.title == row.title,
                              event.plannedStart == start, event.plannedDuration == row.minutes
                        else { throw Failure.conflict }
                        event.status = "scheduled"
                    }
                    event.title = row.title
                    event.plannedStart = start
                    event.plannedDuration = row.minutes
                } else {
                    guard !target.scheduleEvents.contains(where: {
                        $0.officialSessionID == nil && $0.title == row.title && $0.plannedStart == start
                    }) else { throw Failure.conflict }
                    let event = ScheduleEvent(title: row.title, plannedStart: start, plannedDuration: row.minutes, stage: target)
                    event.officialSessionID = row.id
                    context.insert(event)
                }
            }
            for (key, event) in known where starts[key] == nil && event.status == "scheduled" {
                event.status = "officialCancelled"
            }
            target.officialSnapshot = encoded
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
