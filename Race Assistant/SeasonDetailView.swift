import SwiftUI
import SwiftData

struct SeasonDetailView: View {
    @Environment(\.modelContext) private var modelContext

    let season: Season

    @State private var showingAddStage = false
    @State private var stageToEdit: Stage?

    @AppStorage("series.eventScope") private var scope = EventScope.all
    private var sortedStages: [Stage] {
        season.stages.filter(scope.includes).sorted { $0.startDate < $1.startDate }
    }

    @State private var removing: Stage?
    var body: some View {
        List {
            EventFilter(scope: $scope)
            if season.stages.contains(where: { SchedulePresentation.isSafetyCar($0.myRole) || !$0.scheduleEvents.flatMap(\.safetyCarPeriods).isEmpty }) {
            Section {
                NavigationLink { SafetyCarSeasonStatisticsView(season: season) } label: {
                    Label("Статистика SC за сезон", systemImage: "chart.bar")
                }
            }
            }
            if sortedStages.isEmpty {
                ContentUnavailableView(
                    "Нет этапов",
                    systemImage: "flag.checkered",
                    description: Text(season.stages.isEmpty ? "Добавьте первое событие сезона" : "Измените фильтр мероприятий")
                )
            } else {
                ForEach(sortedStages) { stage in
                    NavigationLink {
                        StageDetailView(stage: stage)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 7) {
                                TestingBadge(stage: stage)
                                Text(stage.name)
                                    .font(.headline)

                                if stage.scheduleUpdatedAt != nil {
                                    Text("ОБНОВЛЕНО")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                }
                            }

                            if let circuit = stage.circuit {
                                Text(circuit.name)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }

                            Text(
                                "\(stage.startDate.formatted(date: .abbreviated, time: .omitted)) — \(stage.endDate.formatted(date: .abbreviated, time: .omitted))"
                            )
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button(role: .destructive) {
                            removing = stage
                        } label: {
                            Label("Удалить", systemImage: "trash")
                        }

                        Button {
                            stageToEdit = stage
                        } label: {
                            Label("Изменить", systemImage: "pencil")
                        }
                        .tint(.blue)
                    }
                }
            }
        }
        .alert("Удалить этап вместе с заметками, ссылками и GPS-треками?", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), presenting: removing) { stage in
            if !stage.scheduleEvents.flatMap(\.safetyCarPeriods).contains(where: \.isActive) {
                Button("Удалить", role: .destructive) { deleteStage(stage) }
            }
            Button("Отмена", role: .cancel) {}
        } message: { stage in
            if stage.scheduleEvents.flatMap(\.safetyCarPeriods).contains(where: \.isActive) {
                Text("Сначала завершите выезд SC.")
            } else { Text(stage.name) }
        }
        .navigationTitle("Сезон \(String(season.year))")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showingAddStage = true
                } label: {
                    Image(systemName: "plus")
                }
            }
        }
        .sheet(isPresented: $showingAddStage) {
            AddStageView(season: season)
        }
        .sheet(item: $stageToEdit) { stage in
            EditStageView(stage: stage)
        }
    }

    private func deleteStage(_ stage: Stage) {
        let periods = stage.scheduleEvents.flatMap(\.safetyCarPeriods)
        guard !periods.contains(where: \.isActive) else { return }
        let ids = periods.compactMap(\.localTrackID)
        modelContext.delete(stage)

        do {
            try modelContext.save()
            for id in ids { try TrackVault.local.remove(id) }
        } catch {
            print("Ошибка удаления этапа: \(error)")
        }
    }
}
