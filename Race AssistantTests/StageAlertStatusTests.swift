import Foundation
import Testing
@testable import Race_Assistant

@MainActor
struct StageAlertStatusTests {
    @Test func startIndicationTracksEligibilityIndependentlyOfAdvanceReminders() {
        let series = Championship(name: "Series")
        series.isFollowed = true
        let now = Date()
        let stage = Stage(name: "Stage", startDate: now, endDate: now.addingTimeInterval(3600),
                          season: Season(year: 2027, championship: series))
        let race = ScheduleEvent(title: "Race", plannedStart: now.addingTimeInterval(600),
                                 plannedDuration: 10, stage: stage, isRace: true)
        stage.scheduleEvents = [race]
        func summary() -> String { StageAlertStatus.startSummary(for: stage, now: now) }

        #expect(summary() == "Выкл. без явного участия")
        stage.participation = .athlete
        #expect(stage.notificationMode == .none)
        #expect(summary() == "По участию")
        stage.notificationMode = .myRole
        stage.stageRemind1Minute = true
        #expect(summary() == "По участию")
        stage.participationClasses = [RaceClass(name: "GT")]
        #expect(summary() == "Нет подходящих стартов впереди")
        stage.participationClasses = []
        race.status = "red_flag"
        #expect(summary() == "Пауза до снятия красного флага")
        race.status = "officialCancelled"
        #expect(summary() == "Нет подходящих стартов впереди")
        race.status = "scheduled"
        #expect(StageAlertStatus.startSummary(for: stage, now: race.plannedStart) == "Нет подходящих стартов впереди")
    }
}
