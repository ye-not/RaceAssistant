import Network
import SwiftData
import SwiftUI

@MainActor
enum Grandstand {
  // The catalog has discipline metadata, but the persisted user model does not.
  static let disciplines: [String: String] = {
    struct Catalog: Decodable {
      struct Entry: Decodable { let name, discipline: String }
      let series: [Entry]
    }
    guard let url = Bundle.main.url(forResource: "RaceAssistantSeed", withExtension: "json"),
      let data = try? Data(contentsOf: url),
      let catalog = try? JSONDecoder().decode(Catalog.self, from: data)
    else { return [:] }
    let labels = [
      "Formula": "Формулы", "Endurance": "Выносливость", "Karting": "Картинг",
      "Motorsport": "Автоспорт", "Stock car": "Сток-кары",
    ]
    var result = ["Dakar Rally": "Ралли-рейды", "Formula 1": "Формулы", "FIA WEC": "Выносливость"]
    for item in catalog.series where result[item.name] == nil {
      result[item.name] = labels[item.discipline] ?? item.discipline
    }
    return result
  }()

  static func discipline(_ stage: Stage) -> String {
    disciplines[stage.season?.championship?.name ?? ""] ?? "Без категории"
  }

  static func color(_ name: String) -> Color {
    switch name {
    case "Формулы": .blue
    case "Картинг": .green
    case "Выносливость": .purple
    case "Ралли-рейды": .orange
    case "GT": .indigo
    case "Без категории": .gray
    default: .teal
    }
  }

  static func priority(_ stage: Stage) -> Int {
    switch stage.participation {
    case .athlete: 0
    case .official: 1
    case .spectator: 2
    case .unspecified: 3
    }
  }

  static func covers(_ stage: Stage, day: Date, calendar: Calendar = .current) -> Bool {
    guard let span = calendar.dateInterval(of: .day, for: day) else { return false }
    if stage.startDate < span.end && stage.endDate >= span.start { return true }
    return stage.scheduleEvents.contains {
      $0.status != "officialCancelled" && $0.plannedStart < span.end
        && ($0.plannedStart >= span.start || SchedulePresentation.end($0) > span.start)
    }
  }

  // Round-robin only inside an equal day and participation tier.
  static func ordered(_ input: [Stage], now: Date) -> [Stage] {
    let calendar = Calendar.current
    let today = calendar.startOfDay(for: now)
    var seen = Set<PersistentIdentifier>()
    let unique = input.filter {
      $0.season?.championship != nil && seen.insert($0.persistentModelID).inserted
    }
    let days = Dictionary(grouping: unique) { max(today, calendar.startOfDay(for: $0.startDate)) }
    var result: [Stage] = []
    for date in days.keys.sorted() {
      let tiers = Dictionary(grouping: days[date] ?? [], by: priority)
      for tier in tiers.keys.sorted() {
        let sorted = (tiers[tier] ?? []).sorted {
          if $0.startDate != $1.startDate { return $0.startDate < $1.startDate }
          return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        var counts: [PersistentIdentifier: Int] = [:]
        var rounds: [[Stage]] = []
        for item in sorted {
          guard let series = item.season?.championship else { continue }
          let id = series.persistentModelID
          let round = counts[id, default: 0]
          if rounds.count == round { rounds.append([]) }
          rounds[round].append(item)
          counts[id] = round + 1
        }
        result.append(contentsOf: rounds.joined())
      }
    }
    return result
  }

  static func dates(_ stage: Stage) -> String {
    let format = Date.FormatStyle.dateTime.day().month(.abbreviated).locale(
      Locale(identifier: "ru_RU"))
    let start = stage.startDate.formatted(format)
    if Calendar.current.isDate(stage.startDate, inSameDayAs: stage.endDate) { return start }
    return start + " – " + stage.endDate.formatted(format)
  }
}

struct GrandstandView: View {
  let inbox: UpdateInbox
  let reader: UpdateReader
  @Binding var opened: RaceUpdate?
  let source: [Stage]
  @AppStorage("home.eventScope") private var scope = EventScope.all
  private var stages: [Stage] { source.filter(scope.includes) }
  @State private var discipline = ""
  @State private var week = 0
  @State private var offline = false
  @State private var selected: Stage?
  @State private var series: Championship?
  @State private var selectedDay: Date?

  private func weekStrip(_ now: Date) -> some View {
    let calendar = Calendar.current
    let anchor = calendar.date(byAdding: .weekOfYear, value: week, to: now) ?? now
    let start = calendar.dateInterval(of: .weekOfYear, for: anchor)?.start ?? anchor
    let days = (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: start) }
    let entries = days.map { day in stages.filter { Grandstand.covers($0, day: day) } }
    let legend = Set(entries.joined().map(Grandstand.discipline)).sorted()
    return VStack(spacing: 10) {
      HStack {
        Button {
          week -= 1
        } label: {
          Image(systemName: "chevron.left").frame(width: 38, height: 32)
        }
        .accessibilityLabel("Предыдущая неделя")
        Spacer()
        Button {
          week = 0
        } label: {
          Text(anchor.formatted(.dateTime.month(.wide).year().locale(Locale(identifier: "ru_RU"))))
            .font(.headline)
        }.accessibilityLabel("Текущая неделя")
        Spacer()
        Button {
          week += 1
        } label: {
          Image(systemName: "chevron.right").frame(width: 38, height: 32)
        }
        .accessibilityLabel("Следующая неделя")
      }
      HStack(spacing: 2) {
        ForEach(days.indices, id: \.self) { offset in
          let date = days[offset]
          dayLink(date, events: entries[offset], today: calendar.isDate(date, inSameDayAs: now))
        }
      }
      .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
      if !legend.isEmpty {
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: 12) {
            ForEach(legend, id: \.self) { name in
              HStack(spacing: 4) {
                Circle().fill(Grandstand.color(name)).frame(width: 6, height: 6)
                Text(name).font(.caption2)
              }
            }
          }
        }
      }
      if offline {
        Label("Без сети · сохранённые данные", systemImage: "wifi.slash").font(.caption)
      }
      if !stages.contains(where: { Grandstand.covers($0, day: now) }) {
        Text("Сегодня событий нет").font(.subheadline).foregroundStyle(.secondary)
      }
    }.padding(.horizontal, 8).buttonStyle(.borderless)
  }

  private func dayLink(_ day: Date, events: [Stage], today: Bool) -> some View {
    let categories = Set(events.map(Grandstand.discipline)).sorted()
    let mine = events.contains(where: \.isInterested)
    return Button {
      selectedDay = day
    } label: {
      VStack(spacing: 4) {
        Text(day.formatted(.dateTime.weekday(.short).locale(Locale(identifier: "ru_RU")))).font(
          .caption2)
        Text(day.formatted(.dateTime.day())).font(.body.bold())
          .frame(width: 32, height: 32)
          .foregroundStyle(today ? Color.white : Color.primary)
          .background(today ? Color.blue : Color.clear, in: Circle())
        HStack(spacing: 2) {
          if events.contains(where: \.isTesting) { Image(systemName: "testtube.2").font(.system(size: 10)).foregroundStyle(.teal) }
          if mine { Image(systemName: "star.fill").font(.system(size: 9)).foregroundStyle(.orange) }
          ForEach(categories.prefix(3), id: \.self) { name in
            Circle().fill(Grandstand.color(name)).frame(width: 5, height: 5)
          }
        }.frame(height: 10)
      }.frame(maxWidth: .infinity).contentShape(Rectangle())
    }
    .accessibilityLabel(
      day.formatted(date: .complete, time: .omitted) + ", событий " + String(events.count)
        + (mine ? ", мои, " : ", ") + categories.joined(separator: ", ")
    )
    .accessibilityIdentifier("day." + String(Calendar.current.component(.weekday, from: day)))
  }

  var body: some View {
    TimelineView(.everyMinute) { tick in
      let now = tick.date
      let all = Grandstand.ordered(SchedulePresentation.upcoming(stages, now: now), now: now)
      let future = all.filter {
        $0.startDate >= (Calendar.current.dateInterval(of: .day, for: now)?.end ?? now)
      }
      let filtered = future.filter { discipline.isEmpty || Grandstand.discipline($0) == discipline }
      List {
        if !inbox.items(reader, at: .now, banners: true).isEmpty {
          UpdateStrip(inbox: inbox, reader: reader, opened: $opened)
        }
        Section {
          EventFilter(scope: $scope)
          weekStrip(now).listRowInsets(EdgeInsets(top: 10, leading: 4, bottom: 10, trailing: 4))
        }
        if !all.isEmpty {
          Section {
            ScrollView(.horizontal) {
              LazyHStack(spacing: 10) {
                ForEach(all.prefix(8)) { stage in
                  Button {
                    selected = stage
                  } label: {
                    FeatureCard(stage: stage, now: now)
                  }.buttonStyle(.plain)
                    .containerRelativeFrame(.horizontal) { width, _ in width - 18 }
                    .accessibilityIdentifier("feature." + stage.name)
                }
              }.scrollTargetLayout()
            }
            .scrollTargetBehavior(.viewAligned)
            .scrollIndicators(.hidden)
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
          }
        }
        Section {
          Picker("Дисциплина", selection: $discipline) {
            Text("Все").tag("")
            ForEach(
              Set(future.map(Grandstand.discipline)).union([discipline]).sorted().filter {
                !$0.isEmpty
              }, id: \.self
            ) { name in
              Text(name).tag(name)
            }
          }
          .accessibilityIdentifier("home.discipline")
          if filtered.isEmpty {
            Text(
              scope == .tests ? "Предстоящих тестов нет" : (discipline.isEmpty ? "Предстоящих этапов нет" : "Нет этапов в выбранной дисциплине")
            ).foregroundStyle(.secondary)
          }
          ForEach(filtered.prefix(5)) { stage in
            GrandstandRow(stage: stage, selected: $selected, series: $series)
          }
          if filtered.count > 5 {
            Text("Скрыто \(filtered.contains(where: \.isTesting) ? "событий" : "этапов") — \(filtered.count - 5)").foregroundStyle(.secondary)
              .accessibilityIdentifier("upcoming.hiddenCount")
          }
          NavigationLink {
            UpcomingStagesView(initialScope: scope)
          } label: {
            Label(
              scope == .tests ? "Все предстоящие тесты" : (future.isEmpty ? "Текущие и предстоящие этапы" : "Все предстоящие этапы"),
              systemImage: "calendar")
          }
        } header: {
          Text("Предстоящие события")
        } footer: {
          Text(
            "По дням · сначала спортсмены, затем судьи и подписки. Звезда отмечает ваши этапы. Цвет точек соответствует дисциплине."
          )
        }
      }
    }
    .navigationDestination(item: $series) { ChampionshipDetailView(championship: $0) }
    .navigationDestination(item: $selectedDay) { UpcomingStagesView(day: $0, initialScope: scope) }
    .navigationDestination(item: $selected) { StageDetailView(stage: $0) }
    .environment(\.locale, Locale(identifier: "ru_RU"))
    .task {
      #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.environment["RA_UI_NO_PATH"] == "1" {
          offline = true
          return
        }
      #endif
      let monitor = NWPathMonitor()
      let statuses = AsyncStream<Bool> { stream in
        monitor.pathUpdateHandler = { path in stream.yield(path.status == .unsatisfied) }
        stream.onTermination = { _ in monitor.cancel() }
        monitor.start(queue: DispatchQueue(label: "Grandstand.connectivity"))
      }
      for await status in statuses { offline = status }
    }
  }
}

private struct FeatureCard: View {
  let stage: Stage
  let now: Date
  var body: some View {
    let events = SchedulePresentation.events(stage)
    let active = SchedulePresentation.current(events, now: now)
    let next = events.first { $0.plannedStart > now }
    VStack(alignment: .leading, spacing: 7) {
      HStack {
        Text(stage.season?.championship?.name ?? "").font(.subheadline.bold())
        Spacer()
        if !stage.isTesting { Image(systemName: "flag.checkered") }
      }
      TestingBadge(stage: stage)
      Text(stage.name).font(.title2.bold()).fixedSize(horizontal: false, vertical: true)
      Text(Grandstand.dates(stage) + " · " + (stage.circuit?.name ?? "Место не указано")).font(
        .subheadline)
      if stage.isInterested {
        Label(stage.participationTitle, systemImage: stage.participation.symbol).font(
          .caption.bold())
      }
      if stage.scheduleEvents.contains(where: { $0.isRace && $0.status == "red_flag" }) {
        Label("Красный флаг", systemImage: "flag.fill")
      } else if let active {
        Text("Сейчас · " + active.title)
      } else if let next {
        Text(
          "Далее · " + next.title + " · "
            + RaceZone.label(next.plannedStart, zone: RaceZone.zone(stage), pattern: "d MMM HH:mm ZZZZ"))
      } else {
        Text(Grandstand.covers(stage, day: now) ? "Сегодня" : "Предстоит")
        if stage.scheduleEvents.isEmpty {
          Text("Пока только даты").font(.caption)
        } else {
          Text("Больше нет подходящих сессий").font(.caption)
        }
      }
      if let date = stage.scheduleUpdatedAt {
        Text("Расписание от " + date.formatted(date: .abbreviated, time: .shortened)).font(
          .caption2)
      }
    }.padding().frame(maxWidth: .infinity, alignment: .leading)
      .foregroundStyle(.white)
      .background(
        LinearGradient(
          colors: [Color(red: 0.1, green: 0.23, blue: 0.43), .indigo], startPoint: .topLeading,
          endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 18))
  }
}

struct GrandstandRow: View {
  let stage: Stage
  @Binding var selected: Stage?
  @Binding var series: Championship?
  var body: some View {
    VStack(alignment: .leading, spacing: 5) {
      if let series = stage.season?.championship {
        Button(series.name) { self.series = series }
          .accessibilityIdentifier("series." + stage.name)
          .font(.subheadline.weight(.semibold)).foregroundStyle(.blue)
      }
      Button {
        selected = stage
      } label: {
        VStack(alignment: .leading, spacing: 4) {
          TestingBadge(stage: stage)
          Text(stage.name).font(.headline)
          Text(Grandstand.dates(stage) + " · " + Grandstand.discipline(stage)).font(.subheadline)
          if let first = SchedulePresentation.events(stage).first {
            Text(RaceZone.label(first.plannedStart, zone: RaceZone.zone(stage), pattern: "d MMM HH:mm ZZZZ")).font(.caption)
          }
          if let circuit = stage.circuit {
            Text(circuit.name).font(.caption).foregroundStyle(.secondary)
          }
          if stage.isInterested {
            Label(stage.participationTitle, systemImage: stage.participation.symbol).font(.caption)
              .foregroundStyle(.orange)
          }
        }.frame(maxWidth: .infinity, alignment: .leading).foregroundStyle(.primary).contentShape(
          Rectangle())
      }
      .accessibilityIdentifier("round." + stage.name)
    }.buttonStyle(.borderless)
  }
}
