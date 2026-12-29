import CoreLocation
import Foundation
import Testing
import SwiftData
@testable import Race_Assistant

@MainActor
struct ExplorerTests {
    @Test func names() {
        for (name, query) in [("Formula 1"," F-1 "), ("Formula 1","формула  1"), ("СМП РСКГ","smp rskg"),
                              ("СМП РСКГ","Российская серия"), ("REC","Russian Endurance Challenge"),
                              ("European Le Mans Series", "ELMS"), ("FIA WEC","world endurance")] {
            let item = ExplorerItem(Championship(name: name), now: .now)
            #expect(ExplorerOptions().results([item], query: query).count == 1)
        }
        let track = Circuit(name: "KazanRing Canyon", shortName: "KR", city: "Казань", country: "Россия")
        track.configurations = [CircuitConfiguration(name: "Спринт")]
        for query in ["казанринг", "kazan", " KR ", "Rossiya", "SPRINT", "Казань"] {
            #expect(CircuitListView.matches(track, query: query))
        }
        #expect(!CircuitListView.matches(track, query: "unknown"))
    }

    @Test func combinationsAndOrder() throws {
        let schema = AppModelContainer.schema
        let db = try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)])
        let track = Circuit(name: "T", country: "Россия")
        let series = Championship(name: "Formula 1")
        let season = Season(year: 2027, championship: series)
        let now = Date.now
        let stage = Stage(name: "Round", startDate: now, endDate: now, season: season, circuit: track)
        db.mainContext.insert(stage)
        try db.mainContext.save()
        let local = Championship(name: "Amateur")
        let items = [ExplorerItem(series, now: now), ExplorerItem(local, now: now)]
        var options = ExplorerOptions()
        series.isFollowed = true
        #expect(options.results(items).map(\.name) == ["Amateur","Formula 1"])
        for order in [ExplorerOptions.Order.date, .favorites] {
            options.order = order
            #expect(options.results(items).map(\.name) == ["Formula 1","Amateur"])
        }
        options.country = "Россия"
        options.discipline = "Формулы"
        options.followed = true
        options.upcoming = true
        #expect(options.count == 4)
        #expect(options.results(items, query: "ф1").map(\.name) == ["Formula 1"])
        #expect(options.results(items, query: "нет").isEmpty)
        options = ExplorerOptions()
        options.country = ""
        #expect(options.results(items).map(\.name) == ["Amateur"])
        #expect(options.results([]).isEmpty)
        let tracks = ExplorerItem.tracks([track], stages: [stage], now: now)
        #expect(tracks.first?.next === stage)
        #expect(ExplorerOptions(country: "Россия", upcoming: true).results(tracks, query: "t").count == 1)
    }
}

extension ExplorerTests {
    @Test func reopenWithSubscriptionsAndPrivateRecords() throws {
        let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let schema = AppModelContainer.schema
        func open() throws -> ModelContainer {
            let config = ModelConfiguration(schema: schema, url: root.appendingPathComponent("test.store"), cloudKitDatabase: .none)
            return try ModelContainer(for: schema, configurations: [config])
        }
        let now = Date.now
        let planID: UUID
        do {
            let store = try open()
            let series = Championship(name: "REC")
            let track = Circuit(name: "Test")
            let season = Season(year: 2027, championship: series)
            let stage = Stage(name: "Local", startDate: now, endDate: now, season: season, circuit: track)
            series.isFollowed = true
            series.personalLinks = "https://example.org/series"
            season.personalLinks = "https://example.org/season"
            track.followsCircuit = true
            stage.followsStage = true
            stage.pinnedToCalendar = true
            stage.personalNote = "Note"
            stage.personalLinks = "https://example.org/local"
            stage.notificationMode = .myRole
            stage.participation = .athlete
            let plan = PersonalPlan(title: "Arrival", start: now)
            plan.stage = stage
            planID = plan.planID
            let race = ScheduleEvent(title: "Race", plannedStart: now, plannedDuration: 30, stage: stage)
            race.actualStart = now
            store.mainContext.insert(plan)
            store.mainContext.insert(SafetyCarPeriod(lapCount: 2, notes: "Local", scheduleEvent: race))
            try store.mainContext.save()
        }
        let db = try open()
        let context = db.mainContext
        let series = try #require(context.fetch(FetchDescriptor<Championship>()).first)
        let track = try #require(context.fetch(FetchDescriptor<Circuit>()).first)
        let items = [ExplorerItem(series, now: now), ExplorerItem(track, stages: series.seasons.flatMap(\.stages), now: now)]
        #expect(ExplorerOptions(followed: true, upcoming: true).results(items).count == 2)
        #expect(ExplorerOptions().results(items, query: "Russian Endurance").count == 1)
        let plan = try #require(context.fetch(FetchDescriptor<PersonalPlan>()).first)
        let stage = try #require(plan.stage)
        #expect(plan.planID == planID && stage.followsStage && stage.pinnedToCalendar)
        #expect(stage.personalNote == "Note" && stage.personalLinks == "https://example.org/local")
        #expect(series.personalLinks == "https://example.org/series" && stage.season?.personalLinks == "https://example.org/season")
        #expect(stage.notificationMode == .myRole && stage.participation == .athlete)
        #expect(stage.scheduleEvents.first?.actualStart == now)
        #expect(stage.scheduleEvents.first?.safetyCarPeriods.first?.lapCount == 2)
        #expect(!context.hasChanges)
    }
}

extension ExplorerTests {
    @Test func mapAndListShareMatchingStages() throws {
        let schema = AppModelContainer.schema
        let db = try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)])
        let track = Circuit(name: "Silverstone Circuit", city: "Сильверстоун", country: "Великобритания")
        let f1 = Championship(name: "Formula 1")
        let wec = Championship(name: "FIA WEC")
        let now = Date.now
        let race = Stage(name: "Race", startDate: now, endDate: now, season: Season(year: 2027, championship: f1), circuit: track)
        let test = Stage(name: "Prologue", startDate: now.addingTimeInterval(86400), endDate: now.addingTimeInterval(90000),
                         season: Season(year: 2027, championship: wec), circuit: track)
        test.eventKind = .test
        db.mainContext.insert(race)
        db.mainContext.insert(test)
        try db.mainContext.save()
        let rows = ExplorerItem.tracks([track, Circuit(name: "Без координат")], stages: [race, test], now: now)
        var options = ExplorerOptions()
        #expect(options.results(rows).count == 2)
        options.championships = [f1.persistentModelID]
        options.eventScope = .tests
        #expect(options.results(rows, now: now).isEmpty)
        options.championships.insert(wec.persistentModelID)
        options.discipline = "Выносливость"
        options.country = track.country
        options.followed = true
        options.upcoming = true
        #expect(options.results(rows, now: now).isEmpty)
        track.followsCircuit = true
        #expect(options.results(rows, query: "Silverstone", now: now).first?.next === test)
        #expect(options.results(rows, query: "race", now: now).isEmpty)
        #expect(options.results(rows, now: now.addingTimeInterval(500000)).isEmpty)
        options.discipline = "Формулы"
        #expect(options.results(rows, now: now).isEmpty)
        options.eventScope = .races
        #expect(options.results(rows, now: now).first?.next === race)
        track.followsCircuit = false
        #expect(options.results(rows, now: now).isEmpty)
    }
}

extension ExplorerTests {
    @Test func mapCoordinatesRespectLocalEdits() throws {
        let local = Circuit(name: "Local", country: "RU")
        let rows = ExplorerItem.tracks([local], stages: [], now: .now)
        #expect(ExplorerOptions(country: "Россия").results(rows, query: "россия").count == 1)
        #expect(ExplorerOptions().results(rows, query: "RU").count == 1)
        #expect(CircuitPoint.catalog.count == 106)
        for point in CircuitPoint.catalog.values {
            let track = Circuit(name: point.name, city: point.city, country: point.country)
            let coordinate = try #require(CircuitPoint.coordinate(track))
            #expect(coordinate.latitude == point.latitude && coordinate.longitude == point.longitude)
            #expect(track.latitude == nil && track.longitude == nil)
        }
        let track = Circuit(name: "Smolensk Ring", city: "Смоленск", country: "Россия")
        #expect(CircuitPoint.coordinate(track) != nil)
        track.city = "Другой город"
        #expect(CircuitPoint.coordinate(track) == nil)
        track.city = "Дорогобуж"
        track.latitude = 12.5
        #expect(CircuitPoint.coordinate(track) == nil)
        track.longitude = 180.1
        #expect(CircuitPoint.coordinate(track) == nil)
        track.longitude = -20
        #expect(CircuitPoint.coordinate(track)?.latitude == 12.5)
        #expect(CircuitPoint.coordinate(track)?.longitude == -20)
        track.latitude = .nan
        #expect(CircuitPoint.coordinate(track) == nil)
        #expect(CircuitPoint.coordinate(Circuit(name: "Local")) == nil)
    }
}
