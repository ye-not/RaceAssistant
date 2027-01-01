import SwiftUI
import SwiftData

struct CalendarFilters: Codable, Equatable {
    var personal = false
    var subscriptionsOnly = false
    var seriesFilter = ""
    var circuitFilter = ""
    var discipline = ""
    var sortOrder = 0

    static func load(_ defaults: UserDefaults = .standard) -> Self {
        defaults.data(forKey: "calendar.filters").flatMap { try? JSONDecoder().decode(Self.self, from: $0) } ?? Self()
    }
    func save(_ defaults: UserDefaults = .standard) {
        defaults.set(try? JSONEncoder().encode(self), forKey: "calendar.filters")
    }
}

struct UpcomingStagesView: View {
    @Query private var stages: [Stage]
    @State private var filters: CalendarFilters
    @State private var search = ""
    @State private var configuring = false

    @Query(sort: \PersonalPlan.start) private var plans: [PersonalPlan]
    @State private var selected = Date.now
    @AppStorage("calendar.month") private var month = true
    @State private var creating = false
    @State private var editing: PersonalPlan?
    @Binding private var personalRequest: Date?
    @State private var week: Date?
    private let day: Date?
    private let root: Bool

    @AppStorage("calendar.eventScope") private var savedScope = EventScope.all
    @State private var localScope: EventScope
    private var scope: EventScope { root ? savedScope : localScope }

    init(day: Date? = nil, initialScope: EventScope = .all, initialDiscipline: String = "", personal: Bool = false, root: Bool = false, initialDay: Date = .now, personalRequest: Binding<Date?> = .constant(nil)) {
        _personalRequest = personalRequest
        self.root = root
        _selected = State(initialValue: initialDay)
        _localScope = State(initialValue: initialScope)
        self.day = day
        let saved = root ? CalendarFilters.load() : CalendarFilters(personal: personal, discipline: initialDiscipline)
        _filters = State(initialValue: saved)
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
            scope.includes(stage) &&
            (filters.seriesFilter.isEmpty || stage.season?.championship?.name == filters.seriesFilter) &&
            (filters.circuitFilter.isEmpty || stage.circuit?.name == filters.circuitFilter) &&
            (!filters.personal || stage.inPlanner) &&
            (filters.discipline.isEmpty || Grandstand.discipline(stage) == filters.discipline) &&
            (!filters.subscriptionsOnly || stage.followsStage || stage.circuit?.followsCircuit == true || stage.season?.championship?.isFollowed == true) &&
            (search.isEmpty || [stage.searchTerms, stage.season?.championship?.name ?? "", stage.circuit?.name ?? ""]
                .contains { $0.localizedCaseInsensitiveContains(search) })
        }
    }

    private func sortedRows(_ matches: [Stage]) -> [Stage] {
        if root && filters.sortOrder == 0 { return Grandstand.ordered(matches, now: selected) }
        if let day, filters.sortOrder == 0 { return Grandstand.ordered(matches, now: day) }
        return matches.sorted { lhs, rhs in
            if lhs.isInterested != rhs.isInterested { return lhs.isInterested }
            if filters.sortOrder == 1 {
                let a = lhs.season?.championship?.name ?? "", b = rhs.season?.championship?.name ?? ""
                if a != b { return a < b }
            }
            if filters.sortOrder == 2 {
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
            return (link.map(scope.includes) ?? true) && (filters.seriesFilter.isEmpty || link?.season?.championship?.name == filters.seriesFilter)
                && (filters.circuitFilter.isEmpty || link?.circuit?.name == filters.circuitFilter)
                && (filters.discipline.isEmpty || link.map(Grandstand.discipline) == filters.discipline)
                && (!filters.subscriptionsOnly || link?.followsStage == true || link?.circuit?.followsCircuit == true || link?.season?.championship?.isFollowed == true)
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
                Picker("Показывать", selection: $filters.personal) {
                    Text("Все").tag(false)
                    Text("Моё").tag(true)
                }.pickerStyle(.segmented)
                Button(month ? "Неделя" : "Месяц") { month.toggle() }
                    .buttonStyle(.borderless).accessibilityIdentifier("calendar.week")
            }
            PlannerGrid(selected: $selected, month: $month, stages: matches, plans: entries)
        }
        Section(RaceZone.label(selected, zone: RaceZone.zone(nil), pattern: "EEEE, d MMMM · ZZZZ")) {
            ForEach(entries.filter { $0.covers(selected, calendar: RaceZone.calendar(nil)) }) { item in
                Button { editing = item } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Label(item.title, systemImage: item.remind ? "bell.fill" : "person.fill").bold()
                        Text(RaceZone.label(item.start, zone: RaceZone.zone(nil), pattern: "d MMM HH:mm") +
                             (item.end.map { " – " + RaceZone.label($0, zone: RaceZone.zone(nil), pattern: "d MMM HH:mm") } ?? ""))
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
        let calendar = RaceZone.calendar(nil)
        let rows = sortedRows(root ? matches.filter { Grandstand.covers($0, day: selected, calendar: calendar) } : matches)
        return List {
            EventFilter(scope: root ? $savedScope : $localScope)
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
            if !mine.isEmpty { Section("Мои события") { stageRows(mine) } }
            if !others.isEmpty { Section(mine.isEmpty ? "События" : "Другие события") { stageRows(others) } }
            if rows.isEmpty && !entries.contains(where: { $0.covers(selected, calendar: RaceZone.calendar(nil)) }) { Text(scope == .tests ? "Тестов с такими условиями нет" : (upcoming.isEmpty && day != nil ? "В этот день соревнований нет" : "Этапов с такими условиями нет")).foregroundStyle(.secondary) }
        }
        .searchable(text: $search, prompt: "Событие, серия или автодром")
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
        .onChange(of: filters) { _, value in if root { value.save() } }
        .onChange(of: personalRequest, initial: true) { _, value in
            if let value {
                search = ""
                filters.seriesFilter = ""
                filters.circuitFilter = ""
                filters.discipline = ""
                filters.subscriptionsOnly = false
                selected = value
                filters.personal = true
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
                    TestingBadge(stage: stage)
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
                Toggle("Мой календарь", isOn: $filters.personal)
                Toggle("Только подписки", isOn: $filters.subscriptionsOnly)
                Picker("Дисциплина", selection: $filters.discipline) {
                    Text("Все").tag("")
                    ForEach(Set(upcoming.map(Grandstand.discipline)).sorted(), id: \.self) { Text($0).tag($0) }
                }
                Picker("Сортировка внутри разделов", selection: $filters.sortOrder) {
                    Text("По дате").tag(0)
                    Text("По серии").tag(1)
                    Text("По автодрому").tag(2)
                }
                NavigationLink {
                    SearchableOptionsView(title: "Серия", allTitle: "Все серии", options: seriesNames, selection: $filters.seriesFilter)
                } label: { LabeledContent("Серия", value: filters.seriesFilter.isEmpty ? "Все (\(seriesNames.count))" : filters.seriesFilter) }
                NavigationLink {
                    SearchableOptionsView(title: "Автодром", allTitle: "Все автодромы", options: circuitNames, selection: $filters.circuitFilter)
                } label: { LabeledContent("Автодром", value: filters.circuitFilter.isEmpty ? "Все (\(circuitNames.count))" : filters.circuitFilter) }
                Button("Сбросить фильтры") { if root { savedScope = .all } else { localScope = .all }; filters.seriesFilter = ""; filters.circuitFilter = ""; filters.personal = false; filters.sortOrder = 0; filters.subscriptionsOnly = false; filters.discipline = ""; search = "" }
                Text("В «Моё» входят личные записи, этапы с участием, подпиской на серию и добавленные вручную. Удерживайте этап для управления подписками и календарём. Подписки на автодром и этап доступны в «Только подписки» и не меняют роль и напоминания.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .navigationTitle("Фильтры и сортировка")
            .toolbar { Button("Готово") { configuring = false } }
        }
    }
}
