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

    @State private var week: Date?
    private let day: Date?
    private let root: Bool

    init(day: Date? = nil, personal: Bool = false, root: Bool = false) {
        self.root = root
        self.day = day
        _interestedOnly = State(initialValue: personal)
    }

    static func overlaps(_ stage: Stage, week: Date, calendar: Calendar = .current) -> Bool {
        guard let interval = calendar.dateInterval(of: .weekOfYear, for: week) else { return false }
        let last = max(stage.endDate, stage.scheduleEvents.map(SchedulePresentation.end).max() ?? stage.endDate)
        return stage.startDate < interval.end && last >= interval.start
    }

    private var upcoming: [Stage] {
        if let day { return stages.filter { $0.season?.championship != nil && Grandstand.covers($0, day: day) } }
        guard let week else { return SchedulePresentation.upcoming(stages, now: .now) }
        return stages.filter { $0.season?.championship != nil && Self.overlaps($0, week: week) }
    }

    private func shift(_ count: Int) {
        week = Calendar.current.date(byAdding: .weekOfYear, value: count, to: week ?? .now)
    }

    private var seriesNames: [String] { Array(Set(upcoming.compactMap { $0.season?.championship?.name })).sorted() }
    private var circuitNames: [String] { Array(Set(upcoming.compactMap { $0.circuit?.name })).sorted() }

    private var visible: [Stage] {
        let matches = upcoming.filter { stage in
            (seriesFilter.isEmpty || stage.season?.championship?.name == seriesFilter) &&
            (circuitFilter.isEmpty || stage.circuit?.name == circuitFilter) &&
            (!interestedOnly || stage.isInterested) &&
            (search.isEmpty || [stage.name, stage.season?.championship?.name ?? "", stage.circuit?.name ?? ""]
                .contains { $0.localizedCaseInsensitiveContains(search) })
        }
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

    var body: some View {
        List {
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
            let rows = visible
            let mine = rows.filter(\.isInterested)
            let others = rows.filter { !$0.isInterested }
            if !mine.isEmpty { Section("Мои этапы") { stageRows(mine) } }
            if !others.isEmpty { Section(mine.isEmpty ? "Этапы" : "Другие этапы") { stageRows(others) } }
            if rows.isEmpty { Text(upcoming.isEmpty && day != nil ? "В этот день соревнований нет" : "Этапов с такими условиями нет").foregroundStyle(.secondary) }
        }
        .searchable(text: $search, prompt: "Этап, серия или автодром")
        .navigationTitle(day?.formatted(.dateTime.day().month(.abbreviated).year().locale(Locale(identifier: "ru_RU"))) ?? (week == nil ? (root ? "Календарь" : "Текущие и предстоящие этапы") : "Календарь недели"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if day == nil { Button { week = week == nil ? .now : nil } label: { Label("Неделя", systemImage: "calendar") }
                .accessibilityIdentifier("calendar.week") }
            Button { configuring = true } label: { Label("Настроить", systemImage: "slider.horizontal.3") } }
        .sheet(isPresented: $configuring) { settings }
    }

    private func stageRows(_ values: [Stage]) -> some View {
        ForEach(values) { stage in
            NavigationLink { StageDetailView(stage: stage) } label: {
                VStack(alignment: .leading, spacing: 5) {
                    Text(stage.season?.championship?.name ?? "")
                        .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    Text(stage.name).font(.headline)
                    if Calendar.current.startOfDay(for: stage.endDate) < Calendar.current.startOfDay(for: .now) && !Grandstand.covers(stage, day: .now) { Text("Завершён").font(.caption) }
                    Text(Grandstand.dates(stage) + " · " + String(Calendar.current.component(.year, from: stage.endDate)))
                        .font(.subheadline).foregroundStyle(.secondary)
                    if let circuit = stage.circuit { Label(circuit.name, systemImage: "road.lanes").font(.caption).foregroundStyle(.secondary) }
                    if stage.isInterested { Label(stage.participationTitle, systemImage: stage.participation.symbol).font(.caption).foregroundStyle(.orange) }
                }
            }
        }
    }

    private var settings: some View {
        NavigationStack {
            Form {
                Toggle("С выбранным участием", isOn: $interestedOnly)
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
                Button("Сбросить фильтры") { seriesFilter = ""; circuitFilter = ""; interestedOnly = false; sortOrder = 0 }
                Text("Сначала показаны этапы с выбранным участием. Мои этапы — те, где выбрано участие официального лица, спортсмена или зрителя. Автодромы перечислены для всех текущих и предстоящих этапов, независимо от текущего фильтра.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .navigationTitle("Фильтры и сортировка")
            .toolbar { Button("Готово") { configuring = false } }
        }
    }
}
