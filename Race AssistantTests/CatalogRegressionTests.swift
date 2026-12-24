import Foundation
import Testing
@testable import Race_Assistant

@MainActor
struct CatalogRegressionTests {
    @Test func oldEmptyStageClassSetIncludesOnlyClassesUsedByItsSchedule() {
        let used = RaceClass(name: "TCR")
        let unrelated = RaceClass(name: "GT4")
        let championship = Championship(name: "Серия")
        championship.raceClasses = [used, unrelated]
        let season = Season(year: 2026, championship: championship)
        let stage = Stage(name: "Этап", startDate: .now, endDate: .now, season: season)
        stage.classesConfigured = true
        let event = ScheduleEvent(title: "Гонка", plannedStart: .now, plannedDuration: 30)
        event.eventClasses = [EventClass(raceClass: used), EventClass(raceClass: used)]
        stage.scheduleEvents = [event]
        #expect(stage.availableClasses.count == 1)
        #expect(stage.availableClasses.first === used)
        #expect(!stage.availableClasses.contains { $0 === unrelated })
    }

    @Test func ongoingStageRemainsInUpcomingAndFilters() {
        let now = Calendar.current.date(from: DateComponents(year: 2026, month: 10, day: 8, hour: 14))!
        let championship = Championship(name: "РСКГ")
        let season = Season(year: 2026, championship: championship)
        let ongoing = Stage(name: "Сдвоенный этап", startDate: now.addingTimeInterval(-86400),
                            endDate: now.addingTimeInterval(86400 * 2), season: season)
        let ended = Stage(name: "Прошедший", startDate: now.addingTimeInterval(-86400 * 5),
                          endDate: now.addingTimeInterval(-86400 * 3), season: season)
        #expect(SchedulePresentation.upcoming([ended, ongoing], now: now).count == 1)
        #expect(SchedulePresentation.upcoming([ended, ongoing], now: now).first === ongoing)
    }

    @Test func stageClassSelectionDoesNotChangeWhenSeriesChanges() {
        let a = RaceClass(name: "GT4")
        let b = RaceClass(name: "TCR")
        let championship = Championship(name: "Серия")
        championship.raceClasses = [a]
        let season = Season(year: 2026, championship: championship)
        let stage = Stage(name: "Этап", startDate: .now, endDate: .now, season: season)
        #expect(stage.availableClasses.first === a)
        stage.raceClasses = [a]; stage.classesConfigured = true
        championship.raceClasses = [b]
        #expect(stage.availableClasses.first === a)
        #expect(stage.availableClasses.count == 1)
    }

    @Test func coordinatesAreOptionalAndValidated() {
        let circuit = Circuit(name: "Новая трасса")
        #expect(!circuit.hasCoordinates)
        circuit.latitude = 55; circuit.longitude = 37
        #expect(circuit.hasCoordinates)
        circuit.latitude = 100
        #expect(!circuit.hasCoordinates)
    }

    @Test func svgViewerRemovesFilterAndCrispEdgesWithoutChangingOriginal() {
        let source = #"<svg viewBox="0 0 10 10"><path filter="url(#shadow)" shape-rendering="crispEdges"/></svg>"#
        let data = Data(source.utf8)
        let cleaned = CircuitSchemeMarkup.svg(data)!
        #expect(!cleaned.contains("filter="))
        #expect(!cleaned.contains("crispEdges"))
        #expect(cleaned.contains("geometricPrecision"))
        #expect(String(data: data, encoding: .utf8) == source)
    }
}

extension CatalogRegressionTests {
    @Test func circuitSearchCoversLocationAndActiveLayouts() {
        let circuit = Circuit(name: "Track", shortName: "T1", city: "Roma", country: "Италия")
        let archived = CircuitConfiguration(name: "Old")
        archived.isArchived = true
        circuit.configurations = [CircuitConfiguration(name: "Karting"), archived]
        for term in ["", "  ", "track", "T1", "rom", " италия ", "KART"] {
            #expect(CircuitListView.matches(circuit, query: term))
        }
        #expect(!CircuitListView.matches(circuit, query: "old"))
    }
}

extension CatalogRegressionTests {
    @Test func weekBoundariesAcrossYear() throws {
        var calendar = Calendar(identifier: .iso8601)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let monday = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 28)))
        let next = try #require(calendar.date(byAdding: .weekOfYear, value: 1, to: monday))
        let stage = Stage(name: "Winter", startDate: monday.addingTimeInterval(-3600), endDate: monday)
        #expect(UpcomingStagesView.overlaps(stage, week: monday, calendar: calendar))
        #expect(!UpcomingStagesView.overlaps(stage, week: next, calendar: calendar))
        stage.startDate = next
        stage.endDate = next
        #expect(!UpcomingStagesView.overlaps(stage, week: monday, calendar: calendar))
        #expect(UpcomingStagesView.overlaps(stage, week: next, calendar: calendar))
    }
}
