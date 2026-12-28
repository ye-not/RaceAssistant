import SwiftUI
import SwiftData

struct ResourceLink {
    let title: String
    let destination: URL

    static func url(_ input: String) -> URL? {
        guard let url = URL(string: input.trimmingCharacters(in: .whitespacesAndNewlines), encodingInvalidCharacters: false),
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              url.host?.isEmpty == false, url.user == nil, url.password == nil else { return nil }
        return url
    }

    init?(_ line: String) {
        let parts = line.split(separator: "|", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
        guard let raw = parts.last, let url = Self.url(raw) else { return nil }
        title = parts.count == 2 && !parts[0].isEmpty ? parts[0] : url.host ?? raw
        destination = url
    }
}

struct PersonalResources: View {
    @Binding var text: String
    var scope: String
    var body: some View {
        let lines = text.split(whereSeparator: \.isNewline).map(String.init)
        let links = lines.compactMap(ResourceLink.init)
        ForEach(links.indices.prefix(2), id: \.self) { i in
            Link(links[i].title, destination: links[i].destination)
        }
        if links.count > 2 {
            DisclosureGroup("Ещё ссылки · \(links.count - 2)") {
                ForEach(links.indices.dropFirst(2), id: \.self) { i in
                    Link(links[i].title, destination: links[i].destination)
                }
            }
        }
        DisclosureGroup("Мои ссылки · \(scope)") {
            Text("По одной ссылке на строку. Можно добавить название через |, например «Билеты | адрес сайта».")
                .font(.caption).foregroundStyle(.secondary)
            TextEditor(text: $text).frame(minHeight: 96).autocorrectionDisabled().textInputAutocapitalization(.never)
                .accessibilityLabel("Личные ссылки")
            if links.count < lines.count {
                Text("Проверьте адреса. Открываются только ссылки http и https без учётных данных.").font(.caption)
            }
        }
    }
}

struct WeekendClock {
    let current: ScheduleEvent?
    let next: ScheduleEvent?
    let progress: Double
    let start: Date
    let finish: Date

    init(_ stage: Stage, events: [ScheduleEvent], now: Date) {
        let calendar = Calendar.current
        let active = events.filter { $0.status == "scheduled" }
        current = SchedulePresentation.current(active, now: now)
        next = active.filter { $0.plannedStart > now }.min { $0.plannedStart < $1.plannedStart }
        let first = calendar.startOfDay(for: stage.startDate)
        let last = calendar.dateInterval(of: .day, for: stage.endDate)?.end ?? stage.endDate
        start = min(first, active.map(\.plannedStart).min() ?? first)
        finish = max(last, active.map(SchedulePresentation.end).max() ?? last)
        let from = active.map(\.plannedStart).min() ?? start
        let until = active.map(SchedulePresentation.end).max() ?? finish
        progress = min(1, max(0, now.timeIntervalSince(from) / max(1, until.timeIntervalSince(from))))
    }
}

struct WeekendHeader: View {
    let stage: Stage
    let now: Date
    let events: [ScheduleEvent]
    var body: some View {
        let clock = WeekendClock(stage, events: events, now: now)
        HStack(spacing: 16) {
            ZStack {
                Circle().stroke(.secondary.opacity(0.16), lineWidth: 6)
                Circle().trim(from: 0, to: clock.progress)
                    .stroke(.teal, style: StrokeStyle(lineWidth: 6, lineCap: .round)).rotationEffect(.degrees(-90))
                if now < clock.start {
                    Text(clock.start, format: .dateTime.day().month(.abbreviated))
                } else {
                    Text(clock.progress, format: .percent.precision(.fractionLength(0)))
                }
            }.font(.caption.bold()).frame(width: 68, height: 68)
            VStack(alignment: .leading, spacing: 5) {
                Text(now < clock.start ? "Предстоит" : now >= clock.finish ? "Завершён" : "Идёт по календарю")
                    .font(.headline)
                Text(stage.startDate.formatted(date: .abbreviated, time: .omitted) +
                     (Calendar.current.isDate(stage.startDate, inSameDayAs: stage.endDate) ? "" :
                        " – " + stage.endDate.formatted(date: .abbreviated, time: .omitted)))
                    .foregroundStyle(.secondary)
                if now < clock.start {
                    Text("До начала дня · \(clock.start, style: .relative)")
                }
                if let current = clock.current {
                    Text("По расписанию · \(current.title)").bold()
                }
                if let next = clock.next {
                    Text("\(next.title) через \(next.plannedStart, style: .relative)").foregroundStyle(.teal)
                }
                if now >= clock.start && now < clock.finish {
                    Text(events.contains { $0.status == "scheduled" } ? "Прогресс по расписанию" : "Прогресс по датам")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }.font(.subheadline)
        }.padding(.vertical, 5)
    }
}

struct WeekendPlan: View {
    @Bindable var stage: Stage
    let day: Date
    @State private var creating = false
    @State private var editing: PersonalPlan?
    var body: some View {
        Section {
            Button("Добавить личное событие", systemImage: "plus") { creating = true }
            ForEach(stage.plans.sorted { $0.start < $1.start }) { plan in
                Button { editing = plan } label: { PlanSummary(plan: plan) }
                NavigationLink("День в календаре") { UpcomingStagesView(root: true, initialDay: plan.start) }
            }
            if stage.plans.isEmpty {
                Text("Добавьте поездку, проживание или встречу на любую дату.").foregroundStyle(.secondary)
                NavigationLink("День в календаре") { UpcomingStagesView(root: true, initialDay: day) }
            }
        }
        Section("Мои заметки") {
            TextField("Заметка об этапе", text: $stage.personalNote, axis: .vertical).lineLimit(2...)
            PersonalResources(text: $stage.personalLinks, scope: "этап")
        }
        .sheet(isPresented: $creating) { PlanEditor(existing: nil, day: day, initialStage: stage) { _ in } }
        .sheet(item: $editing) { item in PlanEditor(existing: item, day: item.start) { _ in } }
    }
}

struct PlanSummary: View {
    let plan: PersonalPlan
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("Личное · \(plan.title)", systemImage: plan.remind ? "bell.fill" : "person.fill").bold()
            Text(RaceZone.label(plan.start, zone: RaceZone.zone(plan.stage), pattern: "d MMM HH:mm") +
                 (plan.end.map { " – " + RaceZone.label($0, zone: RaceZone.zone(plan.stage), pattern: "d MMM HH:mm") } ?? ""))
            if !plan.place.isEmpty { Text(plan.place) }
        }.font(.subheadline).foregroundStyle(.indigo)
    }
}

struct StageResources: View {
    @Bindable var stage: Stage
    @State private var resources: [ResourceLink] = []
    var body: some View {
        Section("Ресурсы") {
            if let site = ResourceLink.url(stage.season?.championship?.website ?? "") {
                Link("Сайт серии", destination: site)
            }
            ForEach(resources.indices, id: \.self) { index in
                Link(resources[index].title, destination: resources[index].destination)
            }
            PersonalResources(text: $stage.personalLinks, scope: "этап")
        }.task(id: stage.name) {
            resources = []
            guard let url = StageScheduleFilesView.bundle(for: stage),
                  let data = try? Data(contentsOf: url),
                  let file = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
            for (key, title) in [("sourceURL", "Источник расписания"), ("streamURL", "Трансляция"),
                                 ("timingURL", "Live Timing"), ("rulesURL", "Регламент"), ("ticketsURL", "Билеты")] {
                if let raw = file[key] as? String, let item = ResourceLink(title + "|" + raw) { resources.append(item) }
            }
        }
    }
}
