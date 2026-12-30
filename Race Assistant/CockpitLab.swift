import Foundation
import SwiftData

struct SyntheticGPS {
    enum Source: String, CaseIterable {
        case live = "GPS", frozen = "Нет обновлений", lost = "Нет GPS"
    }
    private(set) var source = Source.live
    private(set) var speed = 0.0
    private var sample = 0.0
    private(set) var track = MotionTrack(source: .simulator)
    private var instant = Date(timeIntervalSince1970: 0)
    private var position = 0.0
    private var needsAnchor = true
    var meters: Double { (track.meters * 1000).rounded() / 1000 }

    private func fix(_ displacement: Double, accuracy: Double = 0.2) -> MotionFix {
        MotionFix(latitude: 0, longitude: (position + displacement) * 180 / (.pi * 6_371_000),
                  time: instant, accuracy: accuracy, speed: sample / 3.6)
    }

    mutating func anomaly(jump: Bool) {
        anchor()
        instant.addTimeInterval(1)
        let bad = fix(jump ? 20_000 : 1, accuracy: jump ? 1 : 100)
        _ = track.add(bad, now: instant)
    }

    private mutating func anchor() {
        guard needsAnchor else { return }
        track.gap()
        instant.addTimeInterval(0.01)
        let first = fix(0)
        _ = track.add(first, now: instant)
        needsAnchor = false
    }
    private(set) var age = 0.0
    var stale: Bool { source == .frozen && age >= 5 }
    var reading: Double? { source == .lost || stale ? nil : sample }
    var status: String { stale ? "GPS устарел" : source.rawValue }

    mutating func setSpeed(_ value: Double) {
        guard value.isFinite else { return }
        speed = min(300, max(0, value))
        if source == .live { sample = speed }
    }

    mutating func select(_ value: Source) {
        if source == .lost { age = 5 }
        source = value
        if value == .live { age = 0; sample = speed }
    }

    mutating func advance(_ seconds: Double) {
        guard seconds.isFinite, seconds > 0 else { return }
        let valid = source == .live ? seconds : min(seconds, max(0, 5 - age))
        if source != .lost && valid > 0 {
            anchor()
            var remaining = min(valid, 86_400)
            while remaining > 0 {
                let step = min(remaining, 1)
                instant.addTimeInterval(step)
                position += sample / 3.6 * step
                let point = fix(0)
                _ = track.add(point, now: instant)
                remaining -= step
            }
        }
        if source == .lost || valid < seconds || seconds > 86_400 {
            needsAnchor = true
            track.gap()
        }
        if source != .live { age += seconds }
    }
}

enum Crew: String, CaseIterable { case SC, LC, MC }

struct CockpitRun {
    let crew: Crew
    let event: ScheduleEvent
    let start: Date
    let initialMeters: Double
    let period: SafetyCarPeriod?
    var end: Date?
    var finalMeters: Double?
    var warmup = 0
    var laps: Int { period?.lapCount ?? warmup }
    func seconds(_ now: Date) -> Double { max(0, (end ?? now).timeIntervalSince(start)) }
    func meters(_ gps: SyntheticGPS) -> Double { max(0, (finalMeters ?? gps.meters) - initialMeters) }
}

/// Owns a private RATS instance. No app container, environment context, demo registration or send channel.
@MainActor @Observable
final class CockpitLab {
    private let series: TestSeries
    private let roles: [Role]
    private var context: ModelContext { series.container.mainContext }
    var rounds: [Stage] { series.stages }
    private(set) var index = 1
    var stage: Stage { rounds[index] }
    private(set) var crew = Crew.SC
    private(set) var now: Date
    var playing = false
    var rate = 1
    private(set) var gps = SyntheticGPS()
    private(set) var connected = true
    private(set) var delayed = false
    private(set) var pending: [TestSeries.Change] = []
    private(set) var runs: [CockpitRun] = []
    private(set) var active: CockpitRun?
    private(set) var closed = false
    private(set) var message = ""
    var timeline: CockpitTimeline { CockpitTimeline(stage: stage, now: now) }
    var session: ScheduleEvent? { crew == .SC ? CockpitTimeline.race(stage, now: now) : timeline.current }
    var schedule: [ScheduleEvent] { stage.scheduleEvents.sorted { $0.plannedStart < $1.plannedStart } }
    var applied: Set<TestSeries.Change> { series.changes }
    var history: [CockpitRun] {
        (runs + [active].compactMap { $0 }).filter { $0.crew == crew && $0.event.stage === stage }
    }
    var totalSeconds: Double { history.reduce(0) { $0 + $1.seconds(now) } }
    var totalMeters: Double { history.reduce(0) { $0 + $1.meters(gps) } }
    var totalLaps: Int { history.reduce(0) { $0 + $1.laps } }
    var storageIsIsolated: Bool { series.container.configurations.allSatisfy { $0.isStoredInMemoryOnly } }

    init() throws {
        // Fixed anchor for deterministic replay, including the bundled night session.
        let source = try TestSeries(now: Date(timeIntervalSince1970: 1_798_369_200))
        series = source
        now = source.start
        roles = try source.container.mainContext.fetch(FetchDescriptor<Role>())
        guard storageIsIsolated, Crew.allCases.allSatisfy({ crew in roles.contains { $0.shortName == crew.rawValue } })
        else { throw OfficialSchedule.Failure.invalid }
        for item in rounds { item.notificationMode = .none }
        stage.scheduleUpdatedAt = now
        select(.SC)
    }

    func select(_ role: Crew) {
        guard !closed, active == nil else { return }
        crew = role
        stage.myRole = roles.first { $0.shortName == role.rawValue }
        stage.participation = .official
    }

    func choose(_ round: Int) {
        guard !closed, active == nil, rounds.indices.contains(round), round != index else { return }
        playing = false
        index = round
        select(crew)
        now = round == 1 ? series.start : stage.startDate
        gps = SyntheticGPS()
    }

    func speed(_ value: Double) { if !closed { gps.setSpeed(value) } }
    func anomaly(jump: Bool) {
        guard active != nil, !closed else { return }
        gps.anomaly(jump: jump)
        message = jump ? "Скачок отброшен" : "Неточная точка отброшена"
    }
    func signal(_ value: SyntheticGPS.Source) { if !closed { gps.select(value) } }
    func tick(_ elapsed: Double) {
        if playing { advance(elapsed * Double(rate)) }
    }
    func advance(_ seconds: Double) {
        guard !closed, seconds.isFinite, seconds > 0, seconds <= 31_536_000 else { return }
        now.addTimeInterval(seconds)
        gps.advance(seconds)
    }
    func seek(_ date: Date) {
        guard !closed, date.timeIntervalSinceReferenceDate.isFinite,
              abs(date.timeIntervalSince(series.start)) <= 31_536_000 else { return }
        playing = false
        if date >= now { advance(date.timeIntervalSince(now)) }
        else if active == nil { now = date; gps = SyntheticGPS() }
    }

    func link(_ online: Bool, hold: Bool) {
        guard !closed else { return }
        connected = online
        delayed = hold
        deliver()
    }
    func request(_ change: TestSeries.Change) {
        guard !closed, index == 1, !pending.contains(change), !applied.contains(change) else { return }
        pending.append(change)
        deliver()
    }
    private func deliver() {
        guard connected, !delayed else { return }
        while let edit = pending.first {
            do {
                // The normal importer rejects a dirty context. Flush only the private in-memory changes.
                try context.save()
                _ = try series.update(edit)
                series.stage.scheduleUpdatedAt = now
                pending.removeFirst()
                message = "RATS · \(edit.rawValue)"
            } catch {
                message = "RATS · изменение не применено"
                break
            }
        }
    }

    private func sc(_ action: CockpitSC.Action, event: ScheduleEvent) -> Bool {
        do {
            guard try CockpitSC.apply(action, race: event, in: stage,
                periodID: active?.period?.persistentModelID, now: now, context: context) else { return false }
            return true
        } catch {
            message = "Ошибка тестового хранилища"
            return false
        }
    }

    func start() {
        guard !closed, active == nil, let event = session else { return }
        var period: SafetyCarPeriod?
        if crew == .SC {
            guard sc(.start, event: event), let added = event.safetyCarPeriods.first(where: { $0.isActive }) else { return }
            period = added
        }
        active = CockpitRun(crew: crew, event: event, start: now, initialMeters: gps.meters, period: period)
    }

    func lap(_ delta: Int) {
        guard !closed, let run = active, delta == 1 || delta == -1 else { return }
        switch crew {
        case .SC: _ = sc(delta > 0 ? .plus : .minus, event: run.event)
        case .LC: active?.warmup = max(0, run.warmup + delta)
        case .MC: break
        }
    }

    func finish(cancel: Bool = false) {
        guard !closed, var run = active else { return }
        if crew == .SC && !sc(cancel ? .cancel : .finish, event: run.event) { return }
        if !cancel {
            run.end = now
            run.finalMeters = gps.meters
            runs.append(run)
        }
        active = nil
    }

    func close() {
        playing = false
        closed = true
        active = nil
        runs.removeAll()
        pending.removeAll()
        gps = SyntheticGPS()
    }
}
