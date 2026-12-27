import SwiftUI
import SwiftData

struct UpcomingStagesView: View {
    @Query private var stages: [Stage]
    @State private var seriesFilter = ""
    @State private var circuitFilter = ""
    @State private var sortOrder = 0
    @State private var interestedOnly = false
    @State private var search = ""
    @State private var configuring = false

    @Query(sort: \PersonalPlan.start) private var plans: [PersonalPlan]
    @State private var selected = Date.now
    @State private var month = true
    @State private var creating = false
    @State private var editing: PersonalPlan?
    @State private var discipline = ""
    @State private var subscriptionsOnly = false
    @Binding private var personalRequest: Date?
    @State private var week: Date?
    private let day: Date?
    private let root: Bool

    init(day: Date? = nil, personal: Bool = false, root: Bool = false, initialDay: Date = .now, personalRequest: Binding<Date?> = .constant(nil)) {
        _personalRequest = personalRequest
        self.root = root
        _selected = State(initialValue: initialDay)
        self.day = day
        _interestedOnly = State(initialValue: personal)
    }

    static func overlaps(_ stage: Stage, week: Date, calendar: Calendar = .current) -> Bool {
        guard let interval = calendar.dateInterval(of: .weekOfYear, for: week) else { return false }
        let last = max(stage.endDate, stage.scheduleEvents.map(SchedulePresentation.end).max() ?? stage.endDate)
        return stage.startDate < interval.end && last >= interval.start
    }

    private var upcoming: [Stage] {
        if root { return stages.filter { $0.season?.championship != nil } }
        if let day { return stages.filter { $0.season?.championship != nil && Grandstand.covers($0, day: day) } }
        guard let week else { return SchedulePresentation.upcoming(stages, now: .now) }
        return stages.filter { $0.season?.championship != nil && Self.overlaps($0, week: week) }
    }

    private func shift(_ count: Int) {
        week = Calendar.current.date(byAdding: .weekOfYear, value: count, to: week ?? .now)
    }

    private var seriesNames: [String] { Array(Set(upcoming.compactMap { $0.season?.championship?.name })).sorted() }
    private var circuitNames: [String] { Array(Set(upcoming.compactMap { $0.circuit?.name })).sorted() }

    private var filtered: [Stage] {
        upcoming.filter { stage in
            (seriesFilter.isEmpty || stage.season?.championship?.name == seriesFilter) &&
            (circuitFilter.isEmpty || stage.circuit?.name == circuitFilter) &&
            (!interestedOnly || stage.inPlanner) &&
            (discipline.isEmpty || Grandstand.discipline(stage) == discipline) &&
            (!subscriptionsOnly || stage.followsStage || stage.circuit?.followsCircuit == true || stage.season?.championship?.isFollowed == true) &&
            (search.isEmpty || [stage.name, stage.season?.championship?.name ?? "", stage.circuit?.name ?? ""]
                .contains { $0.localizedCaseInsensitiveContains(search) })
        }
    }

    private func sortedRows(_ matches: [Stage]) -> [Stage] {
        if root && sortOrder == 0 { return Grandstand.ordered(matches, now: selected) }
        if let day, sortOrder == 0 { return Grandstand.ordered(matches, now: day) }
        return matches.sorted { lhs, rhs in
            if lhs.isInterested != rhs.isInterested { return lhs.isInterested }
            if sortOrder == 1 {
                let a = lhs.season?.championship?.name ?? "", b = rhs.season?.championship?.name ?? ""
                if a != b { return a < b }
            }
            if sortOrder == 2 {
                let a = lhs.circuit?.name ?? "", b = rhs.circuit?.name ?? ""
                if a != b { return a < b }
            }
            if lhs.startDate != rhs.startDate { return lhs.startDate < rhs.startDate }
            return lhs.name < rhs.name
        }
    }

    private var filteredPlans: [PersonalPlan] {
        plans.filter { item in
            let link = item.stage
            return (seriesFilter.isEmpty || link?.season?.championship?.name == seriesFilter)
                && (circuitFilter.isEmpty || link?.circuit?.name == circuitFilter)
                && (discipline.isEmpty || link.map(Grandstand.discipline) == discipline)
                && (!subscriptionsOnly || link?.followsStage == true || link?.circuit?.followsCircuit == true || link?.season?.championship?.isFollowed == true)
                && (search.isEmpty || [item.title, item.place, link?.name ?? "", link?.season?.championship?.name ?? "", link?.circuit?.name ?? ""].contains { $0.localizedCaseInsensitiveContains(search) })
        }
    }

    @ViewBuilder private func planner(_ matches: [Stage], _ entries: [PersonalPlan]) -> some View {
        let next = Grandstand.ordered(SchedulePresentation.upcoming(matches.filter(\.inPlanner), now: .now), now: .now)
        if !next.isEmpty {
            PlannerCards(stages: next).listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
        }
        Section {
            HStack {
                Picker("Показывать", selection: $interestedOnly) {
                    Text("Все").tag(false)
                    Text("Моё").tag(true)
                }.pickerStyle(.segmented)
                Button(month ? "Неделя" : "Месяц") { month.toggle() }
                    .buttonStyle(.borderless).accessibilityIdentifier("calendar.week")
            }
            PlannerGrid(selected: $selected, month: $month, stages: matches, plans: entries)
        }
        Section(selected.formatted(.dateTime.weekday(.wide).day().month(.wide).locale(Locale(identifier: "ru_RU")))) {
            ForEach(entries.filter { $0.covers(selected) }) { item in
                Button { editing = item } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Label(item.title, systemImage: item.remind ? "bell.fill" : "person.fill").bold()
                        Text(item.start.formatted(date: .abbreviated, time: .shortened) +
                             (item.end.map { " – " + $0.formatted(date: .abbreviated, time: .shortened) } ?? ""))
                        if !item.place.isEmpty { Text(item.place) }
                        if let stage = item.stage { Text(stage.name) }
                    }.font(.subheadline)
                }.tint(.indigo)
            }
        }
    }

    var body: some View {
        let matches = filtered
        let entries = root ? filteredPlans : []
        let rows = sortedRows(root ? matches.filter { Grandstand.covers($0, day: selected) } : matches)
        return List {
            if root { planner(matches, entries) }
            if let week, let interval = Calendar.current.dateInterval(of: .weekOfYear, for: week) {
                Section {
                    HStack {
                        Button { shift(-1) } label: { Image(systemName: "chevron.left") }
                            .accessibilityLabel("Предыдущая неделя")
                        Spacer()
                        Text(interval.start.formatted(date: .abbreviated, time: .omitted) + " – " +
                             interval.end.addingTimeInterval(-1).formatted(date: .abbreviated, time: .omitted))
                            .font(.subheadline).multilineTextAlignment(.center)
                        Spacer()
                        Button { shift(1) } label: { Image(systemName: "chevron.right") }
                            .accessibilityLabel("Следующая неделя")
                    }.buttonStyle(.borderless)
                    Button("Текущая неделя") { self.week = .now }
                    Button("Все предстоящие") { self.week = nil }
                }
            }
            let mine = rows.filter(\.inPlanner)
            let others = rows.filter { !$0.inPlanner }
            if !mine.isEmpty { Section("Мои этапы") { stageRows(mine) } }
            if !others.isEmpty { Section(mine.isEmpty ? "Этапы" : "Другие этапы") { stageRows(others) } }
            if rows.isEmpty && !entries.contains(where: { $0.covers(selected) }) { Text(upcoming.isEmpty && day != nil ? "В этот день соревнований нет" : "Этапов с такими условиями нет").foregroundStyle(.secondary) }
        }
        .searchable(text: $search, prompt: "Этап, серия или автодром")
        .navigationTitle(day?.formatted(.dateTime.day().month(.abbreviated).year().locale(Locale(identifier: "ru_RU"))) ?? (week == nil ? (root ? "Календарь" : "Текущие и предстоящие этапы") : "Календарь недели"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if root { Button { creating = true } label: { Label("Личное событие", systemImage: "plus") }.accessibilityIdentifier("plan.add") }
            if day == nil && !root { Button { week = week == nil ? .now : nil } label: { Label("Неделя", systemImage: "calendar") }
                .accessibilityIdentifier("calendar.week") }
            Button { configuring = true } label: { Label("Настроить", systemImage: "slider.horizontal.3") } }
        .sheet(isPresented: $configuring) { settings }
        .sheet(isPresented: $creating) { PlanEditor(existing: nil, day: selected) { selected = $0 } }
        .sheet(item: $editing) { item in PlanEditor(existing: item, day: selected) { selected = $0 } }
        .onChange(of: personalRequest, initial: true) { _, value in
            if let value {
                search = ""
                seriesFilter = ""
                circuitFilter = ""
                discipline = ""
                subscriptionsOnly = false
                selected = value
                interestedOnly = true
                personalRequest = nil
            }
        }
    }

    private func stageRows(_ values: [Stage]) -> some View {
        ForEach(values) { stage in
            NavigationLink { StageDetailView(stage: stage) } label: {
                VStack(alignment: .leading, spacing: 5) {
                    Text(stage.season?.championship?.name ?? "")
                        .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    Text(stage.name).font(.headline)
                    if Calendar.current.startOfDay(for: stage.endDate) < Calendar.current.startOfDay(for: .now) && !Grandstand.covers(stage, day: .now) { Text("Завершён").font(.caption) }
                    if root {
                        if Grandstand.covers(stage, day: .now) || stage.startDate > .now {
                            Text(Grandstand.covers(stage, day: .now) ? "Сегодня" : "Предстоит")
                            .font(.caption).foregroundStyle(.secondary)
                        }
                        if let weekend = stage.raceWeekend { Text(weekend.name).font(.caption) }
                        if stage.pinnedToCalendar { Label("В моём календаре", systemImage: "bookmark.fill").font(.caption) }
                    }
                    Text(Grandstand.dates(stage) + " · " + String(Calendar.current.component(.year, from: stage.endDate)))
                        .font(.subheadline).foregroundStyle(.secondary)
                    if root && stage.circuit == nil { Text("Место не указано").font(.caption) }
                    if let circuit = stage.circuit { Label(circuit.name, systemImage: "road.lanes").font(.caption).foregroundStyle(.secondary) }
                    if stage.isInterested { Label(stage.participationTitle, systemImage: stage.participation.symbol).font(.caption).foregroundStyle(.orange) }
                }
            }
            .contextMenu { PlannerActions(stage: stage) }
        }
    }

    private var settings: some View {
        NavigationStack {
            Form {
                Toggle("Мой календарь", isOn: $interestedOnly)
                Toggle("Только подписки", isOn: $subscriptionsOnly)
                Picker("Дисциплина", selection: $discipline) {
                    Text("Все").tag("")
                    ForEach(Set(upcoming.map(Grandstand.discipline)).sorted(), id: \.self) { Text($0).tag($0) }
                }
                Picker("Сортировка внутри разделов", selection: $sortOrder) {
                    Text("По дате").tag(0)
                    Text("По серии").tag(1)
                    Text("По автодрому").tag(2)
                }
                NavigationLink {
                    SearchableOptionsView(title: "Серия", allTitle: "Все серии", options: seriesNames, selection: $seriesFilter)
                } label: { LabeledContent("Серия", value: seriesFilter.isEmpty ? "Все (\(seriesNames.count))" : seriesFilter) }
                NavigationLink {
                    SearchableOptionsView(title: "Автодром", allTitle: "Все автодромы", options: circuitNames, selection: $circuitFilter)
                } label: { LabeledContent("Автодром", value: circuitFilter.isEmpty ? "Все (\(circuitNames.count))" : circuitFilter) }
                Button("Сбросить фильтры") { seriesFilter = ""; circuitFilter = ""; interestedOnly = false; sortOrder = 0; subscriptionsOnly = false; discipline = ""; search = "" }
                Text("В «Моё» входят личные записи, этапы с участием, подпиской на серию и добавленные вручную. Удерживайте этап для управления подписками и календарём. Подписки на автодром и этап доступны в «Только подписки» и не меняют роль и напоминания.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .navigationTitle("Фильтры и сортировка")
            .toolbar { Button("Готово") { configuring = false } }
        }
    }
}
