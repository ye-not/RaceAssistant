import Foundation
import Testing
@testable import Race_Assistant

@MainActor
struct ParticipationTests {
    @Test func legacyOfficialAndClassWithoutRole() {
        let sc = Role(name: "Safety Car", shortName: "SC")
        let stage = Stage(name: "Stage", startDate: .now, endDate: .now, myRole: sc)
        let value = RaceClass(name: "GT4", shortName: "GT4")
        let inspection = ScheduleEvent(title: "Medical inspection", plannedStart: .now, plannedDuration: 30, stage: stage)
        inspection.eventClasses = [EventClass(scheduleEvent: inspection, raceClass: value)]
        #expect(stage.participation == .official)
        #expect(stage.isInterested)
        #expect(!SchedulePresentation.relevant(inspection, stage: stage))
        inspection.eventRoles = [EventRole(scheduleEvent: inspection, role: sc)]
        #expect(SchedulePresentation.relevant(inspection, stage: stage))
    }

    @Test func athleteWithoutSelectionIncludesAllClassesAndSpectatorIsExplicit() {
        let stage = Stage(name: "Stage", startDate: .now, endDate: .now)
        let gt4 = RaceClass(name: "GT4", shortName: "GT4")
        let tcr = RaceClass(name: "TCR", shortName: "TCR")
        let practice = ScheduleEvent(title: "Practice", plannedStart: .now, plannedDuration: 30, stage: stage)
        practice.eventClasses = [EventClass(scheduleEvent: practice, raceClass: gt4)]
        #expect(!stage.isInterested)
        stage.participation = .athlete
        #expect(stage.isInterested)
        // Product decision RA-DEV-005, supplement §8, docs/PROJECT.md.
        #expect(SchedulePresentation.relevant(practice, stage: stage))
        let official = ScheduleEvent(title: "Judges", plannedStart: .now, plannedDuration: 10, stage: stage)
        #expect(!SchedulePresentation.relevant(official, stage: stage))
        let unclassified = ScheduleEvent(title: "Race", plannedStart: .now, plannedDuration: 10, stage: stage, isRace: true)
        #expect(SchedulePresentation.relevant(unclassified, stage: stage))
        stage.participationClasses = [tcr]
        #expect(!SchedulePresentation.relevant(practice, stage: stage))
        stage.participationClasses = [gt4]
        #expect(SchedulePresentation.relevant(practice, stage: stage))
        stage.participation = .spectator
        #expect(SchedulePresentation.relevant(practice, stage: stage))
    }

    @Test func interestedStageBeforeEarlierUnselectedAndOrphansExcluded() {
        let championship = Championship(name: "Series")
        let season = Season(year: 2026, championship: championship)
        let now = Date()
        let early = Stage(name: "Early", startDate: now.addingTimeInterval(86400 * 2), endDate: now.addingTimeInterval(86400 * 2), season: season)
        let mine = Stage(name: "Mine", startDate: now.addingTimeInterval(86400 * 5), endDate: now.addingTimeInterval(86400 * 5), season: season)
        mine.participation = .spectator
        let deleted = Stage(name: "Orphan", startDate: now.addingTimeInterval(86400), endDate: now.addingTimeInterval(86400))
        let result = SchedulePresentation.upcoming([early, deleted, mine], now: now)
        #expect(result.count == 2)
        #expect(result.first === mine)
        #expect(result.last === early)
    }

    @Test func watchClearPayloadAndLegacyCompatibility() throws {
        var payload = WatchScheduleData(championshipName: "", seasonYear: 0, stageName: "", circuitName: "", myRole: "", events: [])
        payload.stageAvailable = false
        let data = try JSONEncoder().encode(payload)
        #expect(try JSONDecoder().decode(WatchScheduleData.self, from: data).stageAvailable == false)
        let old = WatchScheduleData(championshipName: "Series", seasonYear: 2026, stageName: "Stage", circuitName: "Circuit", myRole: "SC", events: [])
        let legacy = try JSONDecoder().decode(WatchScheduleData.self, from: JSONEncoder().encode(old))
        #expect(legacy.stageAvailable == nil)
        #expect(legacy.myRole == "SC")
    }
}

extension ParticipationTests {
    @Test func subscriptionIsReversibleAndDoesNotReplaceAssignments() {
        let series = Championship(name: "Series")
        let season = Season(year: 2027, championship: series)
        let stage = Stage(name: "Stage", startDate: .now, endDate: .now, season: season)
        series.isFollowed = true
        #expect(stage.participation == .spectator)
        #expect(stage.explicitParticipation == .unspecified)
        #expect(stage.isInterested)
        #expect(stage.participationRawValue == "unspecified")
        series.isFollowed = false
        #expect(!stage.isInterested)
        series.isFollowed = true
        stage.myRole = Role(name: "Safety Car", shortName: "SC")
        #expect(stage.participation == .official)
        stage.myRole = nil
        stage.participation = .athlete
        #expect(stage.participation == .athlete)
        stage.participation = .spectator
        series.isFollowed = false
        #expect(stage.participation == .spectator)
    }

    @Test func generalOfficialCoversAllAssignedRolesWithoutSpecialization() {
        let stage = Stage(name: "Stage", startDate: .now, endDate: .now)
        stage.participation = .official
        stage.notificationMode = .myRole
        let event = ScheduleEvent(title: "Briefing", plannedStart: .now, plannedDuration: 10, stage: stage)
        for code in ["MC", "SC"] {
            let role = Role(name: code, shortName: code)
            event.eventRoles = [EventRole(scheduleEvent: event, role: role)]
            #expect(SchedulePresentation.relevant(event, stage: stage))
            #expect(NotificationManager.shared.shouldNotify(for: event, stage: stage))
        }
        stage.notificationMode = .none
        #expect(!NotificationManager.shared.shouldNotify(for: event, stage: stage))
        event.eventRoles = [EventRole(scheduleEvent: event, role: nil)]
        #expect(!SchedulePresentation.relevant(event, stage: stage))
    }
}

extension ParticipationTests {
    @Test func inheritedSpectatorDoesNotOptIntoStartAlerts() {
        let series = Championship(name: "Series")
        series.isFollowed = true
        let season = Season(year: 2027, championship: series)
        let stage = Stage(name: "Stage", startDate: .now, endDate: .now, season: season)
        let qualifying = ScheduleEvent(title: "Qualifying", plannedStart: .now, plannedDuration: 10, stage: stage)
        let notifications = NotificationManager.shared
        #expect(!notifications.spectatorStartEnabled(for: qualifying, stage: stage))
        #expect(!notifications.shouldNotify(for: qualifying, stage: stage))
        stage.notificationMode = .myRole
        #expect(notifications.shouldNotify(for: qualifying, stage: stage))
        series.isFollowed = false
        #expect(!notifications.shouldNotify(for: qualifying, stage: stage))
        #expect(StageParticipation.official.title == "Судья / Official")
    }
}

extension ParticipationTests {
    @Test func changeAudienceIsDistinctFromVisibility() {
        let stage = Stage(name: "Test", startDate: .now, endDate: .now)
        stage.participation = .spectator
        let event = ScheduleEvent(title: "Briefing", plannedStart: .now, plannedDuration: 10, stage: stage)
        #expect(SchedulePresentation.relevant(event, stage: stage))
        #expect(SchedulePresentation.changeRecipients([(event, stage, [.added])]).isEmpty)
        event.isRace = true
        #expect(SchedulePresentation.changeRecipients([(event, stage, [.typo, .description, .stream])]).isEmpty)
        for change in [SchedulePresentation.Change.start, .end, .duration, .added, .cancelled, .venue, .audience] {
            let ids = SchedulePresentation.changeRecipients([(event, stage, [change]), (event, stage, [change])])
            #expect(ids == [event.notificationID])
        }
        stage.participation = .official
        let mc = Role(name: "Medical Car", shortName: "MC")
        event.eventRoles = [EventRole(scheduleEvent: event, role: mc)]
        #expect(SchedulePresentation.changeRecipients([(event, stage, [.added])]) == [event.notificationID])
        stage.myRole = Role(name: "Judge", shortName: "J")
        #expect(SchedulePresentation.changeRecipients([(event, stage, [.added])]).isEmpty)
        stage.myRole = mc
        #expect(SchedulePresentation.changeRecipients([(event, stage, [.added])]) == [event.notificationID])
    }
}


extension ParticipationTests {
    @Test func lostAudienceAndOverlappingStagesUseOneOfficialID() {
        let stage = Stage(name: "Stage", startDate: .now, endDate: .now)
        stage.participation = .official
        let mc = Role(name: "Medical Car", shortName: "MC")
        stage.myRole = mc
        let id = UUID()
        let previous = ScheduleEvent(title: "Work", plannedStart: .now, plannedDuration: 5)
        previous.officialSessionID = id
        previous.eventRoles = [EventRole(scheduleEvent: previous, role: mc)]
        let current = ScheduleEvent(title: "Work", plannedStart: .now, plannedDuration: 5)
        current.officialSessionID = id
        let other = Stage(name: "Overlap", startDate: .now, endDate: .now)
        other.participation = .official
        #expect(SchedulePresentation.changeRecipients([(current, stage, [.audience])]).isEmpty)
        #expect(SchedulePresentation.changeRecipients([(previous, stage, [.audience]),
            (current, stage, [.audience])]) == [id])
        current.eventRoles = [EventRole(scheduleEvent: current, role: mc)]
        #expect(SchedulePresentation.changeRecipients([(previous, stage, [.start]),
            (current, other, [.start])]) == [id])
    }
}
