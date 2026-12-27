import Foundation
import Testing
@testable import Race_Assistant

@MainActor
struct WeekendTests {
    @Test func timelineExcludesCancelledAndCoversMidnight() {
        let start = Calendar.current.startOfDay(for: .now)
        let stage = Stage(name: "Weekend", startDate: start, endDate: start)
        let midnight = Calendar.current.date(byAdding: .day, value: 1, to: start)!
        let race = ScheduleEvent(title: "Race", plannedStart: midnight.addingTimeInterval(-600), plannedDuration: 30)
        let cancelled = ScheduleEvent(title: "Void", plannedStart: midnight.addingTimeInterval(10), plannedDuration: 10)
        cancelled.status = "officialCancelled"
        let clock = WeekendClock(stage, events: [race, cancelled], now: midnight)
        #expect(clock.current === race)
        #expect(clock.next == nil)
        #expect(clock.finish == midnight.addingTimeInterval(1200))
        #expect(abs(clock.progress - 1.0 / 3) < 0.001)
        #expect(WeekendClock(stage, events: [race], now: start).next === race)
        #expect(WeekendClock(stage, events: [], now: midnight).progress == 1)
        #expect(WeekendClock(stage, events: [], now: start.addingTimeInterval(-1)).progress == 0)
    }

    @Test func links() {
        #expect(ResourceLink("Эфир | https://example.org/live")?.title == "Эфир")
        #expect(ResourceLink("https://example.org")?.title == "example.org")
        for raw in ["file:///tmp", "javascript:void(0)", "http://", "https://user@example.org", " "] {
            #expect(ResourceLink(raw) == nil)
        }
    }
}

extension WeekendTests {
    @Test func plansAcrossWeekendAndConfigurationPriority() throws {
        let start = Calendar.current.startOfDay(for: .now)
        let track = Circuit(name: "Track")
        let standard = CircuitConfiguration(name: "Default", circuit: track)
        let assigned = CircuitConfiguration(name: "Assigned", circuit: track)
        track.configurations = [standard, assigned]
        track.defaultConfiguration = standard
        let stage = Stage(name: "Weekend", startDate: start, endDate: start, circuit: track)
        #expect(stage.effectiveConfiguration === standard)
        stage.circuitConfiguration = assigned
        #expect(stage.effectiveConfiguration === assigned)
        stage.personalNote = "Packing"
        for offset in -1...1 {
            let date = try #require(Calendar.current.date(byAdding: .day, value: offset, to: start))
            let plan = PersonalPlan(title: "Plan", start: date)
            plan.stage = stage
            #expect(plan.covers(start) == (offset == 0))
            #expect(plan.stage?.personalNote == "Packing")
        }
    }
}
