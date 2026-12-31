import Foundation
import SwiftData

/// Both displays use the same role, interruption and timing rules.
@MainActor
struct CockpitTimeline {
    let events: [ScheduleEvent]
    let halted: ScheduleEvent?
    let current: ScheduleEvent?
    let next: ScheduleEvent?
    let following: ScheduleEvent?
    let hasWork: Bool

    init(stage: Stage?, now: Date) {
        let work = stage.map(SchedulePresentation.events) ?? []
        events = work
        halted = stage.flatMap { value in
            value.scheduleEvents.first {
                $0.isRace && $0.status == "red_flag" && SchedulePresentation.relevant($0, stage: value)
            }
        }
        current = SchedulePresentation.current(work, now: now)
        let future = work.filter { $0.plannedStart > now }
        next = halted == nil ? future.first : nil
        following = halted == nil ? (current == nil ? future.dropFirst().first : future.first) : nil
        hasWork = stage?.participation == .official && stage?.myRole != nil &&
            (halted != nil || work.contains { $0.plannedStart > now || SchedulePresentation.end($0) > now })
    }

    static func race(_ stage: Stage, now: Date) -> ScheduleEvent? {
        SchedulePresentation.current(stage.scheduleEvents.filter(\.isRace), now: now)
    }
}

/// Mutate only the supplied context. A read failure must never roll back unrelated phone edits.
@MainActor
enum CockpitSC {
    enum Action { case start, plus, minus, finish, cancel }

    @discardableResult
    static func apply(_ action: Action, race: ScheduleEvent, in stage: Stage,
                      periodID: PersistentIdentifier?, now: Date, context: ModelContext) throws -> Bool {
        guard stage.modelContext === context, race.modelContext === context, race.stage === stage,
              SchedulePresentation.isSafetyCar(stage.myRole) else { return false }
        let active = try context.fetch(FetchDescriptor<SafetyCarPeriod>()).first {
            $0.isActive && $0.scheduleEvent?.stage === stage
        }
        switch action {
        case .start:
            guard active == nil, CockpitTimeline.race(stage, now: now) === race else { return false }
            if context.hasChanges { try context.save() }
            let period = SafetyCarPeriod(startedAt: now, scheduleEvent: race)
            period.isRunning = true
            context.insert(period)
        case .plus, .minus, .finish, .cancel:
            guard let active, active.scheduleEvent === race, active.persistentModelID == periodID else { return false }
            if context.hasChanges { try context.save() }
            switch action {
            case .plus: active.lapCount += 1
            case .minus: active.lapCount = max(0, active.lapCount - 1)
            case .finish: active.complete(at: now)
            case .cancel:
                if let id = active.localTrackID { RemovalJournal.enqueue([id], in: context) }
                context.delete(active)
            case .start: return false
            }
        }
        // Only this action is pending. Fetch and preflight errors propagate without rollback.
        do { try context.save() }
        catch { context.rollback(); throw error }
        return true
    }
}
