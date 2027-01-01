import SwiftData
import SwiftUI

struct ContentView: View {
  @Environment(\.modelContext) private var modelContext
  @Environment(\.scenePhase) private var scenePhase

  @Query(sort: \Championship.name)
  private var championships: [Championship]

  @Query
  private var stages: [Stage]

  @Query(sort: \Circuit.name) private var circuits: [Circuit]

  @StateObject private var stewardRouter = StewardNotificationRouter.shared
  @State private var showingAddChampionship = false
  @State private var showingStagePicker = false
  @State private var showingSchedulePicker = false
  @State private var circuitToOpen: Circuit?
  @State private var championshipToOpen: Championship?
  @State private var showingTestSeries = false
  @State private var cockpit = false
  @State private var showingBackup = false

  @State private var myStage: Stage?
  @State private var mySeries: Championship?
  @State private var requestedPermission = false
  @State private var calendarPath = NavigationPath()
  @State private var personalRequest: Date?
  @Query(sort: \PersonalPlan.start) private var plans: [PersonalPlan]
  @AppStorage("appearance") private var theme = "system"
  @State private var inbox = UpdateInbox(sample: UpdateInbox.usingFixture)
  @State private var opened: RaceUpdate?
  @State private var tab = 0
  private var reader: UpdateReader {
    var user = UpdateReader()
    user.subscriptions = Set(championships.filter(\.isFollowed).map(\.name))
    if !user.subscriptions.isEmpty { user.roles.insert("spectator") }
    for stage in stages {
      if stage.participation != .unspecified { user.roles.insert(stage.participation.rawValue) }
      if let role = stage.myRole, stage.participation == .official { user.roles.insert(role.shortName) }
    }
    return user
  }
  private var preferences: some View {
    PreferencesView(inbox: inbox, backup: { showingBackup = true }, testSeries: { showingTestSeries = true },
                    cockpit: { cockpit = true })
  }
  var body: some View {
    TabView(selection: $tab) {
      NavigationStack {
        GrandstandView(inbox: inbox, reader: reader, opened: $opened, source: stages)
          .navigationTitle("Race Assistant")
          .navigationBarTitleDisplayMode(.inline)
          .toolbar {
            ToolbarItemGroup(placement: .topBarLeading) {
              Button { calendarPath = NavigationPath(); tab = 1 } label: {
                Label("Открыть календарь", systemImage: "calendar")
              }
              NavigationLink { UpdateCenter(inbox: inbox, reader: reader) } label: {
                let unread = inbox.items(reader, at: .now, banners: false).contains { !inbox.read($0) }
                Label("Сообщения", systemImage: unread ? "envelope.badge.fill" : "envelope")
              }.accessibilityIdentifier("updates.center")
            }
            ToolbarItem(placement: .topBarTrailing) { addMenu }
          }
      }.tag(0).tabItem { Label("Главная", systemImage: "house") }
      NavigationStack(path: $calendarPath) { UpcomingStagesView(root: true, personalRequest: $personalRequest) }
        .tag(1).tabItem { Label("Календарь", systemImage: "calendar") }
      NavigationStack {
        List {
          NavigationLink("Все серии · поиск") { ChampionshipCatalogView() }
          NavigationLink("Все автодромы") { CircuitListView() }
          if AppStores.current.demo == nil {
            ScheduleIndexStatus(base: ContentAPI.endpoint(""))
          }
          Section("Гоночные серии") {
            ForEach(championships.prefix(4)) { series in
              ExplorerRow(item: ExplorerItem(series, now: .now)) {
                if championshipToOpen == nil { championshipToOpen = series }
              }
            }
          }
          Section("Автодромы") {
            ForEach(ExplorerItem.tracks(Array(circuits.prefix(6)), stages: stages, now: .now)) { item in
              ExplorerRow(item: item) {
                if case .track(let track) = item.object, circuitToOpen == nil { circuitToOpen = track }
              }
            }
          }

          NavigationLink {
            ReferenceDataView()
          } label: {
            Label("Редактировать справочники", systemImage: "list.bullet.rectangle")
          }
        }
        .navigationTitle("Обзор")
        .toolbar { addMenu }
        .navigationDestination(item: $circuitToOpen) { CircuitDetailView(circuit: $0) }
        .navigationDestination(item: $championshipToOpen) {
          ChampionshipDetailView(championship: $0)
        }
      }.tag(2).tabItem { Label("Обзор", systemImage: "square.grid.2x2") }
      NavigationStack {
        personal.navigationTitle("Моё")
          .toolbar {
            NavigationLink { preferences } label: { Label("Настройки", systemImage: "gearshape") }
              .accessibilityIdentifier("settings.open")
          }
          .navigationDestination(item: $myStage) { StageDetailView(stage: $0) }
          .navigationDestination(item: $mySeries) { ChampionshipDetailView(championship: $0) }
      }.tag(3).tabItem { Label("Моё", systemImage: "person.crop.circle") }
    }
    .task(id: scenePhase) {
      if scenePhase == .active { await ScheduleSync.shared.activate(modelContext) }
    }
    .task(id: scenePhase) {
      if scenePhase == .active { await ServerStatus.shared.recover(modelContext, inbox: inbox) }
    }
    .preferredColorScheme(theme == "system" ? nil : theme == "dark" ? .dark : .light)
    .task(id: scenePhase) {
      guard scenePhase == .active else { return }
      Metrics.configure()
      Metrics.record(.app_open)
      while !Task.isCancelled {
        await inbox.refresh()
        if !UpdateInbox.usingFixture { await OfficialContent.shared.refresh() }
        do { try await Task.sleep(for: .seconds(900)) } catch { break }
      }
    }
    .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in
      PhoneWatchConnectivityManager.shared.sendPreferredStage()
    }
    .onChange(of: tab) { _, value in
      Metrics.record(.screen_view)
      if value == 1 { Metrics.record(.calendar_open) }
    }
    .onChange(of: cockpit) { _, value in if value { Metrics.record(.cockpit_open) } }
    .sheet(item: $opened) { item in
      NavigationStack {
        UpdateDetail(inbox: inbox, item: item, reader: reader)
          .toolbar { Button("Готово") { opened = nil } }
      }
    }
    .sheet(
      isPresented: $showingAddChampionship
    ) {
      AddChampionshipView {
        championshipToOpen = $0
        tab = 2
      }
    }
    .fullScreenCover(isPresented: $cockpit) { RaceCockpitView() }
    .sheet(isPresented: $showingTestSeries) { TestSeriesView() }
    .sheet(isPresented: $showingBackup) { BackupView() }
    .sheet(isPresented: $showingStagePicker) {
      QuickStagePickerView()
    }
    .sheet(isPresented: $showingSchedulePicker) {
      QuickSchedulePickerView()
    }
    .sheet(item: $stewardRouter.request) { request in
      StewardNotificationDestination(request: request)
    }
    .onChange(of: scenePhase) { _, phase in
      if phase == .active {
        DeploymentGPS.shared.resume()
        Task { _ = await StewardReminderManager.synchronize(modelContext) }
      } else if phase == .background {
        DeploymentGPS.shared.flush()
      }
    }
    .onChange(of: stages.count) { _, _ in
      Task { _ = await StewardReminderManager.synchronize(modelContext) }
    }
    .task(id: scenePhase) {
      // Present the system prompt only once a foreground scene can host it.
      guard scenePhase == .active, !requestedPermission else { return }
      requestedPermission = true
      await NotificationManager.shared.requestPermission()
      // Synchronous UN removals during the first system prompt can block the main thread.
      if case .success(let live) = AppStores.current.live, live === modelContext.container {
        TestSeries.clearOrphanedAlerts()
      }
      _ = await StewardReminderManager.synchronize(modelContext)
    }
  }

  private var addMenu: some View {
    Menu {
      Button("Новый чемпионат", systemImage: "flag") {
        showingAddChampionship = true
      }
      Button("Новый этап", systemImage: "calendar.badge.plus") {
        showingStagePicker = true
      }
      Button("Загрузить расписание", systemImage: "doc.badge.arrow.up") {
        showingSchedulePicker = true
      }
      Divider()
      Button("RATS · Тестовый чемпионат", systemImage: "flag.checkered") {
        showingTestSeries = true
      }
      Button("Резервная копия", systemImage: "externaldrive") { showingBackup = true }
    } label: {
      Image(systemName: "plus")
        .accessibilityLabel("Добавить")
    }

  }

  private func openCalendar(_ date: Date) {
    calendarPath = NavigationPath()
    personalRequest = date
    tab = 1
  }

  @AppStorage("personal.eventScope") private var personalScope = EventScope.all
  private var personal: some View {
    let stages = self.stages.filter(personalScope.includes)
    let mine = Grandstand.ordered(
      SchedulePresentation.upcoming(stages, now: .now).filter(\.inPlanner), now: .now)
    let followed = championships.filter(\.isFollowed)
    let work = stages.filter { $0.participation == .official || $0.participation == .athlete }
      .sorted { $0.startDate > $1.startDate }
    return List {
      EventFilter(scope: $personalScope)
      Section("Ближайшие") {
        if mine.isEmpty { Text("Личных этапов пока нет").foregroundStyle(.secondary) }
        ForEach(mine.prefix(3)) { stage in
          GrandstandRow(stage: stage, selected: $myStage, series: $mySeries)
        }
        Button("Мой календарь") { openCalendar(.now) }
        ForEach(plans.filter { ($0.end ?? $0.start) >= .now && ($0.stage.map(personalScope.includes) ?? true) }.prefix(3)) { plan in
          Button { openCalendar(plan.start) } label: {
            Label(plan.title + " · " + RaceZone.label(plan.start, zone: RaceZone.zone(nil), pattern: "d MMM HH:mm ZZZZ"), systemImage: "calendar")
          }
        }
      }
      Section("Подписки и избранное") {
        ForEach(circuits.filter(\.followsCircuit)) { circuit in
          NavigationLink(circuit.name) { CircuitDetailView(circuit: circuit) }
            .contextMenu { Button("Отписаться") { circuit.followsCircuit = false } }
        }
        ForEach(stages.filter(\.followsStage)) { stage in
          NavigationLink { StageDetailView(stage: stage) } label: { TestingBadge(stage: stage); Text(stage.name) }.contextMenu { PlannerActions(stage: stage) }
        }
        if followed.isEmpty && !circuits.contains(where: \.followsCircuit) && !stages.contains(where: \.followsStage) { Text("Подпишитесь на серию в «Обзоре»").foregroundStyle(.secondary) }
        ForEach(followed) { series in
          NavigationLink(series.name) { ChampionshipDetailView(championship: series) }
        }
      }
      NavigationLink("Настройки") { preferences }
      Section("Инструменты") {
        if RaceCockpitView.available {
          Button("Race Cockpit · тест", systemImage: "steeringwheel") { cockpit = true }
            .accessibilityIdentifier("cockpit.enter")
        }
        NavigationLink("Участие и рабочие этапы") {
          List(work) { stage in NavigationLink { StageDetailView(stage: stage) } label: { TestingBadge(stage: stage); Text(stage.name) } }
            .overlay {
              if work.isEmpty {
                ContentUnavailableView(
                  "Нет рабочих этапов", systemImage: "flag",
                  description: Text("Выберите участие на странице этапа."))
              }
            }.navigationTitle("Рабочие этапы")
        }
        Button("Резервная копия", systemImage: "externaldrive") { showingBackup = true }
        Button("RATS · Тестовый чемпионат", systemImage: "flag.checkered") {
          showingTestSeries = true
        }
      }

    }
  }
}

private struct QuickStagePickerView: View {
  @Environment(\.dismiss) private var dismiss
  @Query private var seasons: [Season]
  @State private var selectedSeason: Season?
  @State private var search = ""

  var body: some View {
    NavigationStack {
      List(
        seasons.filter {
          $0.championship != nil
            && (search.isEmpty
              || ($0.championship?.name ?? "").localizedCaseInsensitiveContains(search)
              || $0.displayName.localizedCaseInsensitiveContains(search))
        }.sorted { $0.year > $1.year }
      ) { season in
        Button("\(season.championship?.name ?? "Чемпионат") · \(season.displayName)") {
          selectedSeason = season
        }
      }
      .overlay {
        if seasons.isEmpty {
          ContentUnavailableView(
            "Сначала добавьте чемпионат и сезон", systemImage: "calendar.badge.plus")
        }
      }
      .searchable(text: $search, prompt: "Серия или сезон")
      .navigationTitle("Выберите сезон")
      .toolbar { Button("Закрыть") { dismiss() } }
      .sheet(item: $selectedSeason) { season in
        AddStageView(season: season) { _ in dismiss() }
      }
    }
  }
}

private struct QuickSchedulePickerView: View {
  @Environment(\.dismiss) private var dismiss
  @Query private var stages: [Stage]
  @State private var search = ""

  var body: some View {
    NavigationStack {
      List(
        stages.filter {
          $0.season?.championship != nil
            && (search.isEmpty || $0.name.localizedCaseInsensitiveContains(search)
              || ($0.season?.championship?.name ?? "").localizedCaseInsensitiveContains(search))
        }.sorted { $0.startDate > $1.startDate }
      ) { stage in
        NavigationLink {
          StageScheduleFilesView(stage: stage)
        } label: {
          VStack(alignment: .leading, spacing: 3) {
            TestingBadge(stage: stage)
            Text(stage.name)
            Text(
              "\(stage.season?.championship?.name ?? "") · \(stage.startDate.formatted(date: .abbreviated, time: .omitted))"
            )
            .font(.caption).foregroundStyle(.secondary)
          }
        }
      }
      .searchable(text: $search, prompt: "Серия или этап")
      .navigationTitle("Выберите этап")
      .toolbar { Button("Закрыть") { dismiss() } }
    }
  }
}
