import Foundation
import SwiftData
import Testing
@testable import Race_Assistant

@MainActor
struct StoreTransitionTests {
    private func container(_ url: URL) throws -> ModelContainer {
        let schema = Schema([Championship.self, Season.self, Stage.self, RaceWeekend.self,
            ScheduleEvent.self, Circuit.self, CircuitConfiguration.self, Role.self, RaceClass.self,
            EventRole.self, EventClass.self, SafetyCarPeriod.self, RaceInterruption.self,
            StewardIncident.self, StewardIncidentTask.self])
        let config = ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none)
        return try ModelContainer(for: schema, configurations: [config])
    }

    private func isolated(_ test: (StoreTransition) throws -> Void) throws {
        let domain = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent(domain)
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        defer {
            defaults.removePersistentDomain(forName: domain)
            try? files.removeItem(at: folder)
        }
        let source = folder.appendingPathComponent("old.store")
        try test(StoreTransition(source: source, defaults: defaults, domain: domain))
    }

    @Test func localDataAndSettingsSurviveRetry() throws {
        try isolated { transition in
            let logo = Data(repeating: 63, count: 2_000_000)
            let when = Date(timeIntervalSince1970: 1_800_000_000)
            let key = "spectatorRaceStartEnabled"
            transition.defaults.set(false, forKey: key)
            try autoreleasepool {
                let previous = try container(transition.source)
                let context = previous.mainContext
                for followed in [false, true] {
                    let series = Championship(name: "Same")
                    series.isFollowed = followed
                    series.logoData = logo
                    let season = Season(year: 2027, championship: series)
                    let stage = Stage(name: "Local", startDate: when, endDate: when, season: season)
                    let activity = ScheduleEvent(title: "My edit", plannedStart: when, plannedDuration: 7, stage: stage)
                    activity.actualDuration = followed ? 5 : 6
                    context.insert(series)
                    context.insert(season)
                    context.insert(stage)
                    context.insert(activity)
                }
                try context.save()
            }
            let original = try Data(contentsOf: transition.source)
            #expect(throws: StoreTransition.Failure.self) {
                try transition.open { url in
                    try Data("interrupted".utf8).write(to: url)
                    throw StoreTransition.Failure.incomplete
                }
            }
            #expect(try Data(contentsOf: transition.source) == original)
            let container = try transition.open(using: self.container)
            let events = try container.mainContext.fetch(FetchDescriptor<ScheduleEvent>())
            #expect(events.count == 2)
            for event in events {
                let championship = try #require(event.stage?.season?.championship)
                #expect(championship.logoData == logo)
                #expect(event.title == "My edit" && event.officialSessionID == nil)
                #expect(event.actualDuration == (championship.isFollowed ? 5 : 6))
            }
            let first = try #require(events.first)
            first.title = "New local edit"
            try container.mainContext.save()
            let reopened = try transition.open(using: self.container)
            let saved = try reopened.mainContext.fetch(FetchDescriptor<ScheduleEvent>())
            #expect(saved.filter { $0.title == "New local edit" }.count == 1)
            let preferences = try transition.previousPreferences()
            #expect(preferences[key] as? Bool == false)
            transition.defaults.set(true, forKey: key)
            transition.defaults.setPersistentDomain(preferences, forName: transition.domain)
            #expect(transition.defaults.object(forKey: key) as? Bool == false)
        }
    }

    @Test func noFallbackAfterActivation() throws {
        try isolated { transition in
            let opened = try transition.open(using: container)
            let current = try #require(opened.configurations.first?.url)
            try Data().write(to: current.deletingLastPathComponent().appendingPathComponent("active"))
            #expect(throws: StoreTransition.Failure.self) { try transition.open(using: container) }
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["RA_LOCAL_V2"] == "1"))
    func legacyMigrationOnCopy() throws {
        try isolated { transition in
            let source = URL.documentsDirectory.appendingPathComponent("Synthetic7659")
            let files = FileManager.default
            for file in try files.contentsOfDirectory(atPath: source.path) {
                try files.copyItem(at: source.appendingPathComponent(file),
                                   to: transition.source.deletingLastPathComponent().appendingPathComponent(file))
            }
            let original = try Data(contentsOf: transition.source)
            #expect(throws: StoreTransition.Failure.self) {
                try transition.open { url in
                    _ = try self.container(url)
                    throw StoreTransition.Failure.incomplete
                }
            }
            #expect(try Data(contentsOf: transition.source) == original)
            let store = try transition.open(using: self.container)
            let periods = try store.mainContext.fetch(FetchDescriptor<SafetyCarPeriod>())
            let period = try #require(periods.first)
            let activity = try #require(period.scheduleEvent)
            #expect(period.lapCount == 3 && activity.actualDuration == 19)
            #expect(activity.officialSessionID == nil && activity.stage?.name == "Previous")
            #expect(try Data(contentsOf: transition.source) == original)
        }
    }
}
