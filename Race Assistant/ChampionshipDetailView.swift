import SwiftUI
import SwiftData

struct ChampionshipDetailView: View {
    @Environment(\.modelContext) private var modelContext
    @State private var errorMessage: String?
    @Bindable var championship: Championship
    @State private var archive = false
    @State private var completed: Set<PersistentIdentifier> = []

    @State private var showingAddSeason = false
    @State private var seasonForNewStage: Season?
    @State private var stageToOpen: Stage?

    @State private var expandedSeasonIDs: Set<PersistentIdentifier> = []
    @State private var didConfigureInitialExpansion = false

    var body: some View {
        List {
            Section {
                CatalogLogo(data: championship.logoData, symbol: "flag.checkered").frame(height: 70).frame(maxWidth: .infinity)
                Text(championship.name).font(.title2.bold())
                if let nearest = SchedulePresentation.upcoming(championship.seasons.flatMap(\.stages), now: .now)
                    .min(by: { $0.startDate < $1.startDate }) {
                    NavigationLink { StageDetailView(stage: nearest) } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(nearest.name).font(.headline)
                            if stageState(nearest) == .current {
                                Text("Идёт по календарю")
                            } else {
                                Text("До начала дня · \(Calendar.current.startOfDay(for: nearest.startDate), style: .relative)")
                            }
                            Text(stageDateText(nearest)).font(.caption).foregroundStyle(.secondary)
                        }
                    }.accessibilityIdentifier("series.next")
                } else {
                    Text("Нет предстоящих этапов").foregroundStyle(.secondary)
                }
                Toggle("Интересуюсь этой серией", isOn: Binding(
                    get: { championship.isFollowed },
                    set: { followed in
                        championship.isFollowed = followed
                        do {
                            try modelContext.save()
                            PhoneWatchConnectivityManager.shared.sendPreferredStage()
                            let inherited = championship.seasons.flatMap(\.stages).filter {
                                $0.explicitParticipation == .unspecified && $0.notificationMode == .myRole
                            }
                            Task {
                                for stage in inherited {
                                    await NotificationManager.shared.rescheduleNotifications(for: stage)
                                }
                            }
                        } catch {
                            modelContext.rollback()
                            errorMessage = error.localizedDescription
                        }
                    }
                ))
                Text("Без выбора участия на этапе вы зритель. Подписка не включает оповещения о стартах автоматически.")
                    .font(.caption).foregroundStyle(.secondary)
                if let url = ResourceLink.url(championship.website) { Link("Сайт серии", destination: url) }
                PersonalResources(text: $championship.personalLinks, scope: "серия")
            }
            if championship.seasons.isEmpty {
                ContentUnavailableView(
                    "Нет сезонов",
                    systemImage: "calendar",
                    description: Text("Добавь первый сезон")
                )
            } else {
                ForEach(sortedSeasons.filter { !archived($0) }) { season in
                    seasonSection(season)
                }
                let past = sortedSeasons.filter { archived($0) }
                if !past.isEmpty {
                    Button(archive ? "Скрыть архив" : "Прошедшие сезоны") { archive.toggle() }
                    if archive { ForEach(past) { season in seasonSection(season) } }
                }
            }
            Section("Настройки") {
                NavigationLink("Логотип и сайт") { ChampionshipBrandView(championship: championship) }
                NavigationLink("Классы соревнования") { ChampionshipClassesView(championship: championship) }
            }
            if championship.seasons.contains(where: { $0.stages.contains { SchedulePresentation.isSafetyCar($0.myRole) || !$0.scheduleEvents.flatMap(\.safetyCarPeriods).isEmpty } }) {
                Section("Статистика SC") {
                    ForEach(sortedSeasons) { season in
                        NavigationLink(season.displayName) { SafetyCarSeasonStatisticsView(season: season) }
                    }
                }
            }
        }
        .navigationTitle(championship.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showingAddSeason = true
                } label: {
                    Image(systemName: "plus")
                }
            }
        }
        .sheet(isPresented: $showingAddSeason) {
            AddSeasonView(championship: championship) { season in
                expandedSeasonIDs.insert(season.persistentModelID)
            }
        }
        .sheet(item: $seasonForNewStage) { season in
            AddStageView(season: season) { stage in
                expandedSeasonIDs.insert(season.persistentModelID)
                stageToOpen = stage
            }
        }
        .navigationDestination(item: $stageToOpen) { stage in
            StageDetailView(stage: stage)
        }
        .onAppear { configureInitialExpansion() }
        .alert("Ошибка сохранения", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("OK") { errorMessage = nil }
        } message: { Text(errorMessage ?? "") }
    }

    private var sortedSeasons: [Season] {
        championship.seasons.sorted {
            if archived($0) != archived($1) { return !archived($0) }
            if seasonContainsToday($0) != seasonContainsToday($1) { return seasonContainsToday($0) }
            if archived($0) { return seasonSortDate($0) > seasonSortDate($1) }
            return seasonSortDate($0) < seasonSortDate($1)
        }
    }

    private func archived(_ season: Season) -> Bool {
        if season.stages.isEmpty {
            return (season.declaredEndYear ?? season.declaredStartYear ?? season.year) < Calendar.current.component(.year, from: .now)
        }
        return season.stages.allSatisfy { stageState($0) == .past }
    }

    private func seasonSortDate(_ season: Season) -> Date {
        if let firstStage = season.stages.map(\.startDate).min() {
            return firstStage
        }

        let year = season.declaredStartYear ?? season.year

        return Calendar.current.date(
            from: DateComponents(year: year, month: 1, day: 1)
        ) ?? .distantPast
    }

    @ViewBuilder
    private func seasonSection(_ season: Season) -> some View {
        let expanded =
            expandedSeasonIDs.contains(season.persistentModelID)

        Section {
            if expanded {
                if season.stages.isEmpty {
                    Text("Нет этапов")
                        .foregroundStyle(.secondary)
                } else {
                    let stages = sortedStages(for: season)
                    let done = stages.filter { stageState($0) == .past }.count
                    let id = season.persistentModelID
                    ProgressView("Прошло по календарю · \(done) из \(stages.count)", value: Double(done), total: Double(stages.count))
                        .font(.subheadline).tint(.teal)
                    if done > 0 && done < stages.count {
                        Button(completed.contains(id) ? "Скрыть прошедшие" : "Показать прошедшие") {
                            if !completed.insert(id).inserted { completed.remove(id) }
                        }
                    }
                    ForEach(stages.filter { done == stages.count || completed.contains(id) || stageState($0) != .past }) { stage in
                        NavigationLink {
                            StageDetailView(stage: stage)
                        } label: {
                            stageRow(stage)
                        }
                        if let circuit = stage.circuit {
                            NavigationLink { CircuitDetailView(circuit: circuit, preferred: stage.effectiveConfiguration) } label: {
                                Label(circuit.name, systemImage: "road.lanes").font(.subheadline)
                            }
                        }
                    }
                }

                @Bindable var linked = season
                PersonalResources(text: $linked.personalLinks, scope: season.displayName)
                Button {
                    seasonForNewStage = season
                } label: {
                    Label("Добавить этап", systemImage: "plus")
                }
            }
        } header: {
            Button {
                toggleSeason(season)
            } label: {
                HStack(spacing: 10) {
                    Image(
                        systemName: expanded
                            ? "chevron.down"
                            : "chevron.right"
                    )
                    .font(.caption.weight(.semibold))
                    .frame(width: 12)

                    Text(season.displayName)
                        .font(.headline)

                    Spacer()

                    Text(stagesCountText(season.stages.count))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    @ViewBuilder
    private func stageRow(_ stage: Stage) -> some View {
        let state = stageState(stage)

        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 7) {
                    if state == .current {
                        Circle()
                            .fill(.green)
                            .frame(width: 7, height: 7)

                        Text("СЕЙЧАС")
                            .font(.caption2)
                            .fontWeight(.semibold)
                            .foregroundStyle(.green)
                    }

                    Text(stage.name)
                        .font(.headline)
                        .foregroundStyle(
                            state == .past
                                ? Color.secondary
                                : Color.primary
                        )

                    if stage.scheduleUpdatedAt != nil {
                        Text("ОБНОВЛЕНО")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                }

                HStack(spacing: 6) {
                    Text(stageDateText(stage))

                }
                .font(.subheadline)
                .foregroundStyle(
                    state == .past ? .tertiary : .secondary
                )
            }

            Spacer()
        }
        .padding(.vertical, 3)
        .opacity(state == .past ? 0.58 : 1.0)
    }

    private enum StageState {
        case past
        case current
        case future
    }

    private func stageState(_ stage: Stage) -> StageState {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let start = calendar.startOfDay(for: stage.startDate)
        let end = calendar.startOfDay(for: max(stage.endDate, stage.scheduleEvents.map(SchedulePresentation.end).max() ?? stage.endDate))

        if today > end { return .past }
        if today >= start && today <= end { return .current }
        return .future
    }

    private func seasonContainsToday(_ season: Season) -> Bool {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())

        if season.stages.contains(where: { stageState($0) == .current }) {
            return true
        }

        if
            let first = season.stages.map(\.startDate).min(),
            let last = season.stages.map(\.endDate).max()
        {
            let start = calendar.startOfDay(for: first)
            let end = calendar.startOfDay(for: last)

            return today >= start && today <= end
        }

        // Declared years are only a fallback for a season with no stages.
        guard season.stages.isEmpty,
              let startYear = season.declaredStartYear
        else {
            return false
        }

        let endYear = season.declaredEndYear ?? startYear
        let currentYear = calendar.component(.year, from: today)

        return currentYear >= startYear && currentYear <= endYear
    }

    private func configureInitialExpansion() {
        guard !didConfigureInitialExpansion else { return }
        didConfigureInitialExpansion = true

        if let currentSeason =
            sortedSeasons.first(where: { !archived($0) && !$0.stages.isEmpty }) ?? sortedSeasons.first(where: { !archived($0) }) {
            expandedSeasonIDs.insert(currentSeason.persistentModelID)
        }
    }

    private func toggleSeason(_ season: Season) {
        let id = season.persistentModelID

        if expandedSeasonIDs.contains(id) {
            expandedSeasonIDs.remove(id)
        } else {
            expandedSeasonIDs.insert(id)
        }
    }

    private func sortedStages(for season: Season) -> [Stage] {
        season.stages.sorted { $0.startDate < $1.startDate }
    }

    private func stageDateText(_ stage: Stage) -> String {
        let calendar = Calendar.current

        if calendar.isDate(stage.startDate, inSameDayAs: stage.endDate) {
            return stage.startDate.formatted(
                .dateTime.day().month(.abbreviated)
            )
        }

        return
            stage.startDate.formatted(
                .dateTime.day().month(.abbreviated)
            )
            + " – "
            + stage.endDate.formatted(
                .dateTime.day().month(.abbreviated)
            )
    }

    private func stagesCountText(_ count: Int) -> String {
        let mod10 = count % 10
        let mod100 = count % 100

        if mod10 == 1 && mod100 != 11 {
            return "\(count) этап"
        }

        if (2...4).contains(mod10) && !(12...14).contains(mod100) {
            return "\(count) этапа"
        }

        return "\(count) этапов"
    }
}
