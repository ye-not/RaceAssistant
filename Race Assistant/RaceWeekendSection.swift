import SwiftUI
import SwiftData

struct RaceWeekendSection: View {
    let stage: Stage
    var body: some View {
        if let weekend = stage.raceWeekend {
            Section("Гоночный уик-энд") {
                NavigationLink {
                    RaceWeekendScheduleView(weekend: weekend)
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(weekend.name)
                        Text("Общее расписание · \(weekend.stages.count) мероприятий")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}

struct RaceWeekendScheduleView: View {
    let weekend: RaceWeekend
    @State private var selectedStage = "Все этапы"
    @State private var showPast = true
    @State private var expandedDays: Set<Date> = []
    private var stages: [Stage] { weekend.stages.sorted { $0.startDate < $1.startDate } }
    private var stageOptions: [(id: String, title: String)] {
        stages.map { ($0.persistentModelID.hashValue.description, "\($0.season?.championship?.name ?? "Без серии") · \($0.name)") }
    }
    private var entries: [ScheduleEvent] {
        stages.filter { selectedStage == "Все этапы" || $0.persistentModelID.hashValue.description == selectedStage }
            .flatMap(\.scheduleEvents)
            .filter { showPast || $0.plannedStart.addingTimeInterval(TimeInterval(max($0.plannedDuration, 0) * 60)) >= Date() }
            .sorted { $0.plannedStart < $1.plannedStart }
    }
    private var days: [Date] {
        Array(Set(entries.map { Calendar.current.startOfDay(for: $0.plannedStart) })).sorted()
    }
    var body: some View {
        List {
            Section {
                Text(weekend.circuit?.name ?? "Автодром не указан")
                    .font(.subheadline).foregroundStyle(.secondary)
                Text("\(weekend.startDate.formatted(date: .abbreviated, time: .omitted)) – \(weekend.endDate.formatted(date: .abbreviated, time: .omitted))")
                    .font(.subheadline)
                Picker("Этап", selection: $selectedStage) {
                    Text("Все этапы").tag("Все этапы")
                    ForEach(stages, id: \.persistentModelID) { stage in
                        Text("\(stage.season?.championship?.name ?? "Без серии") · \(stage.name)")
                            .tag(stage.persistentModelID.hashValue.description)
                    }
                }
                Toggle("Показать прошедшие события", isOn: $showPast)
            }
            if entries.isEmpty {
                ContentUnavailableView("Нет событий", systemImage: "calendar", description: Text("Для выбранного этапа расписание пустое"))
            }
            ForEach(days, id: \.self) { day in
                Section {
                    if !expandedDays.contains(day) {
                        ForEach(entries.filter { Calendar.current.isDate($0.plannedStart, inSameDayAs: day) }, id: \.persistentModelID) { event in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(event.title).font(.headline)
                                    .strikethrough(event.plannedStart.addingTimeInterval(TimeInterval(max(event.plannedDuration, 0) * 60)) < Date())
                                Text(event.plannedStart.formatted(date: .omitted, time: .shortened))
                                if let source = event.stage {
                                    Text("\(source.season?.championship?.name ?? "Без серии") · \(source.name)")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }
                } header: {
                    Button {
                        if expandedDays.contains(day) { expandedDays.remove(day) }
                        else { expandedDays.insert(day) }
                    } label: {
                        HStack {
                            Text(day.formatted(date: .complete, time: .omitted))
                            Spacer()
                            Image(systemName: expandedDays.contains(day) ? "chevron.down" : "chevron.up")
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .navigationTitle(weekend.name)
    }
}

struct RaceWeekendManagementView: View {
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \RaceWeekend.startDate) private var weekends: [RaceWeekend]
    @Query(sort: \Stage.startDate) private var stages: [Stage]
    @State private var selectedWeekend: RaceWeekend?
    @State private var editingName = ""
    @State private var showingRename = false
    @State private var errorMessage: String?
    @State private var showingCreate = false

    var body: some View {
        List {
            ForEach(weekends, id: \.persistentModelID) { weekend in
                NavigationLink {
                    List {
                        Section("Уик-энд") {
                            Text(weekend.name).font(.headline)
                            Text(weekend.circuit?.name ?? "Автодром не указан")
                        }
                        Section("Связанные этапы") {
                            ForEach(weekend.stages, id: \.persistentModelID) { stage in
                                Text("\(stage.season?.championship?.name ?? "Без серии") · \(stage.name)")
                                    .swipeActions { Button("Отвязать", role: .destructive) {
                                        stage.raceWeekend = nil
                                        refresh(weekend)
                                        try? modelContext.save()
                                    } }
                            }
                        }
                        Section("Добавить этап этого автодрома") {
                            ForEach(stages.filter { $0.raceWeekend == nil && $0.circuit?.persistentModelID == weekend.circuit?.persistentModelID }, id: \.persistentModelID) { stage in
                                Button("\(stage.season?.championship?.name ?? "Без серии") · \(stage.name)") {
                                    stage.raceWeekend = weekend
                                    refresh(weekend)
                                    try? modelContext.save()
                                }
                            }
                        }
                    }
                    .navigationTitle(weekend.name)
                } label: {
                    VStack(alignment: .leading) {
                        Text(weekend.name)
                        Text("\(weekend.circuit?.name ?? "Автодром") · \(weekend.stages.count) мероприятий")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .swipeActions {
                    Button("Изменить") {
                        selectedWeekend = weekend; editingName = weekend.name; showingRename = true
                    }.tint(.blue)
                    Button("Удалить", role: .destructive) {
                        if weekend.stages.isEmpty { modelContext.delete(weekend); try? modelContext.save() }
                        else { errorMessage = "Сначала отвяжите все этапы от уик-энда." }
                    }
                }
            }
        }
        .navigationTitle("Гоночные уик-энды")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { showingCreate = true } label: { Image(systemName: "plus") }
            }
        }
        .sheet(isPresented: $showingCreate) {
            NavigationStack {
                List {
                    Section("Создать из этапа") {
                        ForEach(stages.filter { $0.raceWeekend == nil && $0.circuit != nil }, id: \.persistentModelID) { stage in
                            Button("\(stage.season?.championship?.name ?? "Без серии") · \(stage.name)") {
                                let existing = weekends.first {
                                    $0.circuit?.persistentModelID == stage.circuit?.persistentModelID &&
                                    $0.startDate <= stage.endDate && $0.endDate >= stage.startDate
                                }
                                if let existing {
                                    stage.raceWeekend = existing
                                    refresh(existing)
                                } else {
                                    let weekend = RaceWeekend(name: stage.name, startDate: stage.startDate,
                                                              endDate: stage.endDate, circuit: stage.circuit)
                                    modelContext.insert(weekend)
                                    stage.raceWeekend = weekend
                                }
                                try? modelContext.save()
                                showingCreate = false
                            }
                        }
                    }
                }
                .navigationTitle("Новый уик-энд")
                .toolbar { ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") { showingCreate = false }
                } }
            }
        }
        .alert("Название уик-энда", isPresented: $showingRename) {
            TextField("Название", text: $editingName)
            Button("Сохранить") {
                if !editingName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    selectedWeekend?.name = editingName.trimmingCharacters(in: .whitespacesAndNewlines)
                    try? modelContext.save()
                }
            }
            Button("Отмена", role: .cancel) { }
        }
        .alert("Невозможно удалить", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("OK") { errorMessage = nil }
        } message: { Text(errorMessage ?? "") }
    }
    private func refresh(_ weekend: RaceWeekend) {
        if let first = weekend.stages.map(\.startDate).min() { weekend.startDate = first }
        if let last = weekend.stages.map(\.endDate).max() { weekend.endDate = last }
    }
}
