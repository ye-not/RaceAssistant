import Foundation
import Testing

@testable import Race_Assistant

@MainActor
struct GrandstandTests {
  private let day = Calendar.current.startOfDay(for: .now)
  private func stage(_ name: String, _ season: Season, offset: Int = 0) -> Stage {
    let start = Calendar.current.date(byAdding: .day, value: offset, to: day)!
    return Stage(name: name, startDate: start, endDate: start, season: season)
  }

  @Test func rolesAndOverlappingSubscriptions() {
    let series = Championship(name: "FIA Karting")
    series.isFollowed = true
    let season = Season(year: 2027, championship: series)
    let driver = stage("D", season)
    driver.participation = .athlete
    let judge = stage("C", season)
    judge.participation = .official
    let fan = stage("B", season)
    let other = stage("A", Season(year: 2027, championship: Championship(name: "Other")))
    let later = stage("E", season, offset: 1)
    later.participation = .athlete
    let actual = Grandstand.ordered([fan, other, judge, driver, judge, later, fan], now: day)
    #expect(actual.map(\.name) == ["D", "C", "B", "A", "E"])
    #expect(fan.participation == .spectator)
    #expect(Grandstand.discipline(driver) == "Картинг")
    #expect(Grandstand.discipline(other) == "Без категории")
  }

  @Test func equalDatesRotateSeriesWithoutDroppingEvents() {
    let a = Season(year: 2027, championship: Championship(name: "A"))
    let b = Season(year: 2027, championship: Championship(name: "B"))
    let input = [stage("1", a), stage("2", a), stage("3", b)]
    #expect(Grandstand.ordered(input, now: day).map(\.name) == ["1", "3", "2"])
    #expect(Grandstand.ordered([], now: day).isEmpty)
  }

  @Test func boundariesAndOvernight() {
    let season = Season(year: 2027, championship: Championship(name: "B"))
    let round = stage("Night", season, offset: -3)
    round.endDate = day
    let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: day)!
    #expect(Grandstand.covers(round, day: round.startDate))
    #expect(Grandstand.covers(round, day: day.addingTimeInterval(-3600)))
    #expect(Grandstand.covers(round, day: day))
    #expect(!Grandstand.covers(round, day: tomorrow))
    let event = ScheduleEvent(
      title: "Night", plannedStart: tomorrow.addingTimeInterval(-300),
      plannedDuration: 15, stage: round, isRace: true)
    round.scheduleEvents = [event]
    #expect(Grandstand.covers(round, day: tomorrow))
    event.plannedDuration = 5
    #expect(!Grandstand.covers(round, day: tomorrow))
  }
}

extension GrandstandTests {
  @Test func homeSelectionIncludesTodayAndDoesNotRepeatCards() {
    let series = Championship(name: "Formula 1")
    let season = Season(year: 2027, championship: series)
    let rows = (0..<265).map { stage(String($0), season, offset: $0 / 10) }
    let selection = Grandstand.selection(rows, discipline: "Формулы", now: day)
    #expect(selection.count == 265)
    #expect(selection.featured.count == 8)
    #expect(selection.remaining.count == 257)
    #expect(selection.remaining.first === rows[8])
    #expect(Grandstand.selection(rows, discipline: "GT", now: day).count == 0)
    #expect(Grandstand.selection([], discipline: "").featured.isEmpty)
  }
}

extension GrandstandTests {
  @Test func compactSeriesDatesAndVenue() throws {
    let series = Championship(name: "Зимний Кубок СМП Картинг")
    let season = Season(year: 2027, championship: series)
    let item = stage("Этап 3", season)
    let calendar = Calendar.current
    item.startDate = try #require(calendar.date(from: DateComponents(year: 2027, month: 1, day: 15)))
    item.endDate = try #require(calendar.date(from: DateComponents(year: 2027, month: 1, day: 17)))
    #expect(ChampionshipDetailView.stageSummary(item) == "15–17 января")
    let track = Circuit(name: "Картодром Сочи (Пластунка)")
    item.circuit = track
    #expect(ChampionshipDetailView.stageSummary(item) == "15–17 января · Картодром Сочи (Пластунка)")
    track.name = " "
    item.endDate = item.startDate
    #expect(ChampionshipDetailView.stageSummary(item) == "15 января")
    item.startDate = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 31)))
    let span = ChampionshipDetailView.stageSummary(item)
    #expect(span.contains("2026") && span.contains("2027"))
  }
}
