import SwiftUI
import SwiftData

struct ExplorerRow: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dynamicTypeSize) private var size
    @State private var failure: String?
    let item: ExplorerItem
    var compact = false
    let open: () -> Void

    @ViewBuilder private var logo: some View {
        switch item.object {
        case .series(let series): CatalogLogo(data: series.logoData, symbol: "flag.checkered")
        case .track(let track): CatalogLogo(data: track.logoData, symbol: "road.lanes")
        }
    }

    private var location: String {
        switch item.object {
        case .series:
            guard !item.countries.isEmpty else { return "" }
            let rest = item.countries.count - 2
            return "Страны этапов · " + item.countries.prefix(2).joined(separator: ", ") + (rest > 0 ? " +\(rest)" : "")
        case .track(let track):
            return [track.city, ExplorerSearch.country(track.country)].filter { !$0.isEmpty }.joined(separator: ", ")
        }
    }

    private func follow() {
        do {
            switch item.object {
            case .series(let series): try series.setFollowed(!series.isFollowed, in: context)
            case .track(let track):
                track.followsCircuit.toggle()
                do { try context.save() } catch { track.followsCircuit.toggle(); throw error }
            }
            Metrics.record(.subscription_changed)
        } catch { failure = error.localizedDescription }
    }

    var body: some View {
        HStack(spacing: 4) {
            Button(action: open) {
                HStack(spacing: 12) {
                    if !size.isAccessibilitySize { logo.frame(width: 46, height: 40) }
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.name).font(.headline).foregroundStyle(.primary)
                        if let discipline = item.discipline {
                            HStack(spacing: 5) {
                                Circle().fill(Grandstand.color(discipline)).frame(width: 7, height: 7)
                                Text(discipline)
                            }.font(.subheadline)
                        }
                        if !location.isEmpty { Text(location).font(.caption).foregroundStyle(.secondary) }
                        if !compact, let stage = item.next {
                            TestingBadge(stage: stage)
                            let date = stage.startDate.formatted(.dateTime.day().month(.abbreviated).year().locale(Locale(identifier: "ru_RU")))
                            Text("\(date) · \(stage.name)").font(.caption.weight(.medium))
                        } else if !compact {
                            Text("Нет предстоящих этапов").font(.caption).foregroundStyle(.secondary)
                        }
                    }.fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("explorer.open." + item.name)
            Button(action: follow) {
                Image(systemName: item.followed ? "star.fill" : "star")
                    .foregroundStyle(item.followed ? Color.orange : Color.secondary)
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityIdentifier("explorer.follow." + item.name)
            .accessibilityLabel(item.followed ? "Отписаться" : "Подписаться")
            .accessibilityHint(item.name)
        }
        .alert("Не удалось сохранить подписку", isPresented: Binding(
            get: { failure != nil }, set: { if !$0 { failure = nil } }
        )) { Button("OK") {} } message: { Text(failure ?? "") }
    }
}

struct ExplorerList: View {
    let series: Bool
    let items: [ExplorerItem]
    var remove: ((Circuit) -> Void)? = nil
    let open: (ExplorerItem.Object) -> Void
    @AppStorage("search.eventScope") private var scope = EventScope.all
    @State private var search = ""
    @State private var options = ExplorerOptions()
    @State private var filtering = false
    @Environment(\.dynamicTypeSize) private var size

    @State private var mapping = false
    @State private var mapLoaded = false
    @State private var selectedTrack: PersistentIdentifier?

    private var championships: [Championship] {
        let series = items.flatMap(\.events).compactMap { $0.season?.championship }
        return Set(series).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private var filters: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Только подписки", isOn: $options.followed)
                        .accessibilityIdentifier("explorer.onlyFollowed")
                    Toggle("Есть предстоящие этапы", isOn: $options.upcoming)
                        .accessibilityIdentifier("explorer.upcoming")
                }
                Section {
                    if series {
                        Picker("Дисциплина", selection: $options.discipline) {
                            Text("Все").tag(String?.none)
                            ForEach(Set(items.compactMap(\.discipline)).sorted(), id: \.self) { Text($0).tag(Optional($0)) }
                            if items.contains(where: { $0.discipline == nil }) { Text("Не указана").tag(Optional("")) }
                        }
                    } else {
                        EventFilter(scope: $options.eventScope)
                        Picker("Дисциплина", selection: $options.discipline) {
                            Text("Все").tag(String?.none)
                            ForEach(Set(items.flatMap(\.events).map { Grandstand.discipline($0) }).sorted(), id: \.self) {
                                Text($0).tag(Optional($0))
                            }
                        }
                    }
                    Picker(series ? "Страна этапа" : "Страна", selection: $options.country) {
                        Text("Все").tag(String?.none)
                        ForEach(Set(items.flatMap(\.countries)).sorted(), id: \.self) { Text($0).tag(Optional($0)) }
                        if items.contains(where: { $0.countries.isEmpty }) { Text("Не указана").tag(Optional("")) }
                    }
                }
                if !series && !championships.isEmpty {
                    Section("Чемпионаты · можно выбрать несколько") {
                        ForEach(championships) { championship in
                            let id = championship.persistentModelID
                            Button {
                                if !options.championships.insert(id).inserted { options.championships.remove(id) }
                            } label: {
                                HStack {
                                    Text(championship.name).foregroundStyle(.primary)
                                    Spacer()
                                    if options.championships.contains(id) { Image(systemName: "checkmark") }
                                }
                            }.accessibilityAddTraits(options.championships.contains(id) ? .isSelected : [])
                        }
                    }
                }
                Button("Сбросить фильтры") { options = ExplorerOptions(order: options.order) }
                    .disabled(options.count == 0)
            }.navigationTitle("Фильтры")
                .toolbar { Button("Готово") { filtering = false } }
        }
    }

    private func controls(_ total: Int) -> some View {
        let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
        return layout {
            Button {
                filtering = true
            } label: {
                Label(options.count == 0 ? "Фильтры" : "Фильтры · \(options.count)",
                      systemImage: options.count == 0 ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
            }.accessibilityIdentifier("explorer.filters")
            Spacer(minLength: 0)
            if mapping {
                Text("Найдено · \(total)").foregroundStyle(.secondary)
            } else {
                Menu {
                    Picker("Сортировка", selection: $options.order) {
                        ForEach(ExplorerOptions.Order.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                } label: {
                    Label(options.order.rawValue, systemImage: "arrow.up.arrow.down")
                }.accessibilityIdentifier("explorer.order")
            }
        }.buttonStyle(.borderless).font(.subheadline)
    }

    var body: some View {
        let visible = options.results(items, query: search)
        let term = ExplorerSearch.key(search)
        let events = visible.flatMap { $0.matchingEvents(term, scope: series ? scope : options.eventScope, upcomingOnly: options.upcoming) }
            .sorted { $0.startDate < $1.startDate }
        VStack(spacing: 0) {
            if !series && !items.isEmpty {
                VStack(spacing: 8) {
                    Picker("Представление", selection: $mapping) {
                        Text("Список").tag(false)
                        Text("Карта").tag(true)
                    }.pickerStyle(.segmented).accessibilityIdentifier("explorer.mode")
                    controls(visible.count)
                }.padding(.horizontal).padding(.vertical, 8)
            }
            ZStack {
                List {
                    if items.isEmpty {
                        ContentUnavailableView(series ? "Нет чемпионатов" : "Нет автодромов",
                                               systemImage: series ? "flag.checkered" : "road.lanes",
                                               description: Text("Добавьте запись кнопкой «+»."))
                    } else {
                        Section {
                            if series { controls(visible.count) }
                            if series && options.count > 0 {
                                Button("Сбросить фильтры") { options = ExplorerOptions(order: options.order) }
                            }
                        }
                        if !term.isEmpty {
                            Section("Мероприятия · \(events.count)") {
                                if series { EventFilter(scope: $scope) }
                                ForEach(events) { stage in
                                    NavigationLink { StageDetailView(stage: stage) } label: {
                                        VStack(alignment: .leading, spacing: 4) {
                                            TestingBadge(stage: stage)
                                            Text(stage.name).font(.headline)
                                            Text(stage.season?.championship?.name ?? "").font(.subheadline)
                                            Text(Grandstand.dates(stage)).font(.caption)
                                        }
                                    }
                                }
                            }
                        }
                        if visible.isEmpty {
                            ContentUnavailableView {
                                Label("Ничего не найдено", systemImage: "magnifyingglass")
                            } description: {
                                Text("Измените запрос или условия отбора.")
                            } actions: {
                                Button("Показать все") { search = ""; options = ExplorerOptions(order: options.order) }
                            }
                        } else {
                            Section("Найдено · \(visible.count)") {
                                ForEach(visible) { item in
                                    ExplorerRow(item: item) {
                                        if case .track(let track) = item.object, CircuitPoint.coordinate(track) != nil {
                                            selectedTrack = item.id
                                        }
                                        open(item.object)
                                    }
                                        .listRowBackground(selectedTrack == item.id ? Color.indigo.opacity(0.13) : Color(uiColor: .secondarySystemGroupedBackground))
                                        .swipeActions(allowsFullSwipe: false) {
                                            if let remove, case .track(let track) = item.object {
                                                Button("Удалить", role: .destructive) { remove(track) }
                                            }
                                        }
                                }
                            }
                        }
                    }
                }
                .listSectionSpacing(14)
                .scrollDismissesKeyboard(.immediately)
                .opacity(mapping ? 0 : 1)
                .allowsHitTesting(!mapping)
                .accessibilityHidden(mapping)
                if mapLoaded || mapping {
                    CircuitMap(items: visible, selection: $selectedTrack, list: { mapping = false }, open: open)
                        .opacity(mapping ? 1 : 0)
                        .allowsHitTesting(mapping)
                        .accessibilityHidden(!mapping)
                        .onAppear { mapLoaded = true }
                }
            }
        }
        .navigationBarTitleDisplayMode(series ? .automatic : .inline)
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always),
                    prompt: series ? "Название или сокращение" : "Трасса, конфигурация, город или страна")
        .onSubmit(of: .search) { if !search.isEmpty { Metrics.record(.search_used) } }
        .sheet(isPresented: $filtering) { filters }
    }
}
