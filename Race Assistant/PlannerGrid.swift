import SwiftUI
import SwiftData

struct PlannerGrid: View {
    @Binding var selected: Date
    @Binding var month: Bool
    let stages: [Stage]
    let plans: [PersonalPlan]
    private var calendar: Calendar { RaceZone.calendar(nil) }
    private let ru = Locale(identifier: "ru_RU")

    static func dates(_ date: Date, month: Bool, calendar: Calendar = .current) -> [Date] {
        guard let period = calendar.dateInterval(of: month ? .month : .weekOfYear, for: date),
              let first = calendar.dateInterval(of: .weekOfYear, for: period.start)?.start else { return [] }
        let length = calendar.dateComponents([.day], from: first, to: period.end).day ?? 7
        return (0..<((length + 6) / 7 * 7)).compactMap { calendar.date(byAdding: .day, value: $0, to: first) }
    }

    private func move(_ step: Int) {
        selected = calendar.date(byAdding: month ? .month : .weekOfYear, value: step, to: selected) ?? selected
    }

    private func cell(_ date: Date, events: [Stage]) -> some View {
        let active = calendar.isDate(selected, inSameDayAs: date)
        let today = calendar.isDateInToday(date)
        let tests = events.contains(where: \.isTesting)
        let disciplines = Set(events.map(Grandstand.discipline)).sorted()
        let mine = events.contains(where: \.inPlanner) || plans.contains { $0.covers(date, calendar: calendar) }
        return Button { selected = date } label: {
            VStack(spacing: 2) {
                Text(String(calendar.component(.day, from: date)))
                    .font(.subheadline.monospacedDigit().weight(today ? .bold : .regular))
                    .frame(minWidth: 29, minHeight: 27)
                    .foregroundStyle(active ? Color.white : Color.primary)
                    .background(active ? Color.indigo : .clear, in: Capsule())
                    .overlay { if today { Capsule().stroke(.teal, lineWidth: 2) } }
                HStack(spacing: 2) {
                    if tests { Image(systemName: "testtube.2").font(.system(size: 10)).foregroundStyle(.teal) }
                    if mine { Image(systemName: "star.fill").font(.system(size: 8)).foregroundStyle(.orange) }
                    ForEach(disciplines.prefix(3), id: \.self) { name in
                        Circle().fill(Grandstand.color(name)).frame(width: 5, height: 5)
                    }
                }.frame(height: 9)
            }.frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(.plain)
        .opacity(!month || calendar.isDate(date, equalTo: selected, toGranularity: .month) ? 1 : 0.5)
        .accessibilityLabel(RaceZone.label(date, zone: calendar.timeZone, pattern: "d MMMM yyyy"))
        .accessibilityValue((tests ? "Тесты. " : "") + (today ? "Сегодня. " : "") + (mine ? "Моё. " : "") + disciplines.joined(separator: ", "))
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    var body: some View {
        let calendar = self.calendar
        let days = Self.dates(selected, month: month, calendar: calendar)
        let items = days.map { day in stages.filter { Grandstand.covers($0, day: day, calendar: calendar) } }
        VStack(spacing: 5) {
            HStack {
                Button { move(-1) } label: { Image(systemName: "chevron.left").frame(width: 34, height: 40) }
                    .accessibilityLabel(month ? "Предыдущий месяц" : "Предыдущая неделя")
                Spacer()
                DatePicker("Перейти к дате", selection: $selected, displayedComponents: .date)
                    .labelsHidden().environment(\.locale, ru).environment(\.timeZone, calendar.timeZone)
                Spacer()
                Button("Сегодня") { selected = .now }.font(.subheadline)
                Button { move(1) } label: { Image(systemName: "chevron.right").frame(width: 34, height: 40) }
                    .accessibilityLabel(month ? "Следующий месяц" : "Следующая неделя")
            }.buttonStyle(.borderless)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 7), spacing: 1) {
                ForEach(days.prefix(7), id: \.self) { date in
                    Text(RaceZone.label(date, zone: calendar.timeZone, pattern: "EE")).font(.caption).foregroundStyle(.secondary)
                }
                ForEach(days.indices, id: \.self) { i in cell(days[i], events: items[i]) }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    Label("Моё", systemImage: "star.fill").foregroundStyle(.orange)
                    ForEach(Set(items.flatMap { $0.map(Grandstand.discipline) }).sorted(), id: \.self) { name in
                        Circle().fill(Grandstand.color(name)).frame(width: 6, height: 6)
                        Text(name)
                    }
                }.font(.caption2)
            }
        }
    }
}

struct PlannerCards: View {
    let stages: [Stage]
    @State private var destination: Stage?
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack {
                ForEach(stages.prefix(8)) { stage in
                    Button { destination = stage } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(stage.season?.championship?.name ?? "").font(.caption.bold())
                            TestingBadge(stage: stage)
                            Text(stage.name).font(.headline)
                            Text(Grandstand.dates(stage) + " · " + (stage.circuit?.name ?? "Место не указано"))
                            Text(stage.isInterested ? stage.participationTitle : "В моём календаре")
                            if stage.startDate > .now {
                                HStack { Text("До начала"); Text(stage.startDate, style: .relative) }
                            } else { Text("Сегодня") }
                        }.font(.caption).lineLimit(2).padding(12)
                            .frame(width: 255, alignment: .leading)
                            .background(.indigo.opacity(0.12), in: RoundedRectangle(cornerRadius: 16))
                    }.buttonStyle(.plain)
                }
            }
        }.navigationDestination(item: $destination) { StageDetailView(stage: $0) }
    }
}

struct PlannerActions: View {
    @Bindable var stage: Stage
    var body: some View {
        Toggle("Закрепить в «Моё»", isOn: $stage.pinnedToCalendar)
        Toggle("Подписка на этап", isOn: $stage.followsStage).onChange(of: stage.followsStage) { _, _ in Metrics.record(.subscription_changed) }
        if let circuit = stage.circuit {
            @Bindable var linked = circuit
            Toggle("Подписка на автодром", isOn: $linked.followsCircuit)
                .onChange(of: linked.followsCircuit) { _, _ in Metrics.record(.subscription_changed) }
        }
    }
}
