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
  @State private var showingBackup = false

  @State private var myStage: Stage?
  @State private var mySeries: Championship?
  @State private var requestedPermission = false
  @State private var calendarPath = NavigationPath()
  @State private var personalRequest: Date?
  @Query(sort: \PersonalPlan.start) private var plans: [PersonalPlan]
  @State private var tab = 0
  var body: some View {
    TabView(selection: $tab) {
      NavigationStack {
        GrandstandView(stages: stages)
          .navigationTitle("Race Assistant")
          .navigationBarTitleDisplayMode(.inline)
          .toolbar { addMenu }
      }.tag(0).tabItem { Label("Главная", systemImage: "house") }
      NavigationStack(path: $calendarPath) { UpcomingStagesView(root: true, personalRequest: $personalRequest) }
        .tag(1).tabItem { Label("Календарь", systemImage: "calendar") }
      NavigationStack {
        List {
          NavigationLink("Все серии · поиск") { ChampionshipCatalogView() }
          NavigationLink("Все автодромы") { CircuitListView() }
          Section("Гоночные серии") {
            ChampionshipTiles(championships: Array(championships.prefix(4))) { championship in
              guard championshipToOpen == nil else { return }
              championshipToOpen = championship
            }

          }
          Section("Автодромы") {
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
              ForEach(circuits.prefix(6)) { circuit in
                // The grid is a single List row. Push exactly one selected circuit.
                Button {
                  guard circuitToOpen == nil else { return }
                  circuitToOpen = circuit
                } label: {
                  VStack(spacing: 8) {
                    CatalogLogo(data: circuit.logoData, symbol: "road.lanes")
                      .frame(height: 65)
                    Text(circuit.name)
                      .font(.subheadline.weight(.semibold))
                      .multilineTextAlignment(.center)
                      .foregroundStyle(.primary)
                  }
                  .frame(maxWidth: .infinity, minHeight: 112)
                  .padding(8)
                  .background(Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.borderless)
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
          .navigationDestination(item: $myStage) { StageDetailView(stage: $0) }
          .navigationDestination(item: $mySeries) { ChampionshipDetailView(championship: $0) }
      }.tag(3).tabItem { Label("Моё", systemImage: "person.crop.circle") }
    }
    .sheet(
      isPresented: $showingAddChampionship
    ) {
      AddChampionshipView {
        championshipToOpen = $0
        tab = 2
      }
    }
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
      if phase == .active { Task { _ = await StewardReminderManager.synchronize(modelContext) } }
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

  private var personal: some View {
    let mine = Grandstand.ordered(
      SchedulePresentation.upcoming(stages, now: .now).filter(\.inPlanner), now: .now)
    let followed = championships.filter(\.isFollowed)
    let work = stages.filter { $0.participation == .official || $0.participation == .athlete }
      .sorted { $0.startDate > $1.startDate }
    return List {
      Section("Ближайшие") {
        if mine.isEmpty { Text("Личных этапов пока нет").foregroundStyle(.secondary) }
        ForEach(mine.prefix(3)) { stage in
          GrandstandRow(stage: stage, selected: $myStage, series: $mySeries)
        }
        Button("Мой календарь") { openCalendar(.now) }
        ForEach(plans.filter { ($0.end ?? $0.start) >= .now }.prefix(3)) { plan in
          Button { openCalendar(plan.start) } label: {
            Label(plan.title + " · " + plan.start.formatted(date: .abbreviated, time: .shortened), systemImage: "calendar")
          }
        }
      }
      Section("Подписки и избранное") {
        ForEach(circuits.filter(\.followsCircuit)) { circuit in
          NavigationLink(circuit.name) { CircuitDetailView(circuit: circuit) }
            .contextMenu { Button("Отписаться") { circuit.followsCircuit = false } }
        }
        ForEach(stages.filter(\.followsStage)) { stage in
          NavigationLink(stage.name) { StageDetailView(stage: stage) }.contextMenu { PlannerActions(stage: stage) }
        }
        if followed.isEmpty && !circuits.contains(where: \.followsCircuit) && !stages.contains(where: \.followsStage) { Text("Подпишитесь на серию в «Обзоре»").foregroundStyle(.secondary) }
        ForEach(followed) { series in
          NavigationLink(series.name) { ChampionshipDetailView(championship: series) }
        }
      }
      Section("Инструменты") {
        NavigationLink("Участие и рабочие этапы") {
          List(work) { stage in NavigationLink(stage.name) { StageDetailView(stage: stage) } }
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
      Section("Настройки") {
        Link(
          "Настройки приложения в iOS",
          destination: URL(string: UIApplication.openSettingsURLString)!)
        NavigationLink("Диагностика") { DiagnosticsView() }
        NavigationLink(
          "История изменений · \(ReleaseHistory.currentVersion) (\(ReleaseHistory.currentBuild))"
        ) { ReleaseHistoryView() }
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
