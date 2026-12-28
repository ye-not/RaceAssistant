import Testing
import SwiftData
import Foundation
@testable import Race_Assistant

@MainActor
struct CockpitTests {
    @Test func timelineAndClock() throws {
        let lab = try CockpitLab()
        let origin = lab.now
        #expect(lab.timeline.next?.plannedStart == origin.addingTimeInterval(60))
        lab.tick(12)
        #expect(lab.now == origin)
        lab.rate = 10
        lab.playing = true
        lab.tick(6)
        #expect(lab.timeline.current?.notificationID == TestSeries.key(1))
        lab.advance(-4)
        lab.advance(.nan)
        #expect(lab.now == origin.addingTimeInterval(60))
        lab.seek(origin)
        #expect(!lab.playing)
        lab.advance(540)
        let before = try #require(lab.timeline.next)
        #expect(RaceClock.countdown(until: before.plannedStart, now: lab.now) == "60 сек")
        lab.request(.move)
        #expect(lab.timeline.next === before && before.plannedStart.timeIntervalSince(lab.now) == 240)
        lab.advance(240)
        #expect(lab.timeline.current === before)
        lab.advance(120)
        #expect(lab.timeline.current?.notificationID == TestSeries.key(4))
        let empty = CockpitTimeline(stage: nil, now: origin)
        #expect(!empty.hasWork && empty.next == nil && empty.current == nil)
        lab.choose(2)
        #expect(lab.stage.effectiveConfiguration == nil)
        #expect(lab.schedule.contains { $0.isRace })
    }

    @Test func repeatedCommandsAndCrossing() throws {
        let lab = try CockpitLab()
        lab.start()
        #expect(lab.active == nil)
        lab.advance(600)
        lab.start()
        lab.start()
        lab.lap(-1)
        lab.lap(1)
        lab.lap(1)
        lab.lap(-1)
        #expect(lab.totalLaps == 1 && lab.history.count == 1)
        lab.select(.LC)
        lab.choose(0)
        lab.seek(lab.now.addingTimeInterval(-30))
        #expect(lab.crew == .SC && lab.index == 1 && lab.totalSeconds == 0)
        lab.advance(300)
        #expect(lab.active?.event.notificationID == TestSeries.key(3))
        #expect(lab.timeline.current?.notificationID == TestSeries.key(4))
        lab.finish()
        lab.finish()
        #expect(lab.totalSeconds == 300 && lab.runs.count == 1)
        lab.start()
        lab.finish(cancel: true)
        #expect(lab.history.count == 1)
        lab.select(.LC)
        lab.start()
        lab.lap(1)
        lab.lap(-1)
        lab.lap(-1)
        #expect(lab.totalLaps == 0)
        lab.finish()
        lab.select(.MC)
        lab.start()
        lab.lap(1)
        #expect(lab.totalLaps == 0)
        lab.close()
        lab.start()
        #expect(lab.active == nil && lab.runs.isEmpty && lab.closed)
    }

    @Test func scripts() throws {
        for script in CockpitScenario.allCases {
            let lab = try CockpitLab()
            for step in script.steps { lab.perform(step) }
            #expect(lab.active == nil && lab.totalMeters >= 0 && lab.totalSeconds >= 0)
            switch script {
            case .standard: #expect(lab.totalLaps == 2 && lab.totalSeconds == 65)
            case .repeatRun: #expect(lab.runs.count == 2 && lab.totalSeconds == 55 && lab.totalLaps == 2)
            case .signal: #expect(lab.totalMeters == 500 && lab.gps.reading == 0)
            case .leading: #expect(lab.totalLaps == 1 && lab.totalMeters == 1500)
            case .medical: #expect(lab.totalMeters == 775 && lab.totalSeconds == 65)
            case .timing: #expect(lab.timeline.current?.notificationID == TestSeries.key(4))
            case .offline: #expect(lab.connected && lab.totalLaps == 1 && lab.applied == [.add])
            case .publication: #expect(lab.applied.count == 3 && lab.pending.isEmpty)
            case .isolation: #expect(lab.runs.map(\.crew) == [.SC, .LC, .MC])
            }
        }
    }

    @Test func isolationAndTransport() throws {
        let control = try CockpitLab()
        let original = control.stage
        original.personalNote = "Control"
        original.followsStage = true
        let context = try #require(original.modelContext)
        let plan = PersonalPlan(title: "Private")
        plan.stage = original
        context.insert(plan)
        try context.save()
        let source = try PortableBackup.capture(context, defaults: UserDefaults(suiteName: UUID().uuidString)!)
        let lab = try CockpitLab()
        #expect(lab.storageIsIsolated && lab.stage.modelContext !== context)
        lab.link(false, hold: false)
        lab.request(.move)
        lab.request(.move)
        #expect(lab.applied.isEmpty && lab.pending.count == 1)
        lab.link(true, hold: true)
        #expect(lab.applied.isEmpty)
        lab.link(true, hold: false)
        #expect(lab.applied == [.move] && lab.pending.isEmpty)
        for step in CockpitScenario.isolation.steps { lab.perform(step) }
        lab.close()
        let after = try PortableBackup.capture(context, defaults: UserDefaults(suiteName: UUID().uuidString)!)
        #expect(source.counts == after.counts && source.columns == after.columns)
        #expect(original.personalNote == "Control" && original.followsStage && original.plans.count == 1)
        #expect(!context.hasChanges)
    }
}

extension CockpitTests {
    @Test func frozenSignalHoldsLastSample() {
        var gps = SyntheticGPS()
        gps.setSpeed(36)
        gps.select(.frozen)
        gps.setSpeed(144)
        gps.advance(2)
        #expect(gps.reading == 36 && gps.meters == 20)
        gps.advance(6)
        #expect(gps.reading == nil && gps.meters == 50)
        gps.select(.lost)
        gps.advance(30)
        gps.select(.live)
        #expect(gps.reading == 144 && gps.meters == 50)
        gps.setSpeed(-10)
        #expect(gps.reading == 0)
    }

    @Test func carPlayRejectsForeignModelsAndStaleCommands() throws {
        let lab = try CockpitLab()
        let other = try CockpitLab()
        lab.advance(600)
        let race = try #require(lab.session)
        let context = try #require(lab.stage.modelContext)
        let foreign = try #require(other.stage.modelContext)
        other.stage.personalNote = "Unsaved"
        let refused = try CockpitSC.apply(.start, race: race, in: lab.stage, periodID: nil, now: lab.now, context: foreign)
        #expect(!refused && foreign.hasChanges && other.stage.personalNote == "Unsaved")
        lab.start()
        let first = try #require(lab.active?.period?.persistentModelID)
        lab.finish()
        lab.start()
        lab.stage.personalNote = "Pending"
        let replay = try CockpitSC.apply(.finish, race: race, in: lab.stage, periodID: first, now: lab.now, context: context)
        #expect(!replay && lab.active?.period?.isActive == true && context.hasChanges)
        #expect(lab.stage.personalNote == "Pending")
    }
}
