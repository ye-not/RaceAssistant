import SwiftUI
import SwiftData
import UserNotifications

struct StageDetailView: View {
    @Environment(\.modelContext) private var modelContext

    @Query(sort: \Role.name)
    private var allRoles: [Role]

    @Query private var storedSafetyCarPeriods: [SafetyCarPeriod]
    @Query private var storedInterruptions: [RaceInterruption]
    @ScaledMetric(relativeTo: .headline) private var timeColumnWidth: CGFloat = 82
    let stage: Stage
    var isTestDay = false
    @State private var page = 0
    @AppStorage("clock.mode") private var displayMode = "device"
    @Environment(\.timeZone) private var deviceZone
    private var raceCalendar: Calendar {
        var calendar = RaceZone.calendar(stage)
        if displayMode == "device" { calendar.timeZone = deviceZone }
        return calendar
    }
    private func dayLabel(_ date: Date) -> String {
        RaceZone.label(date, zone: raceCalendar.timeZone, pattern: "EEEE, d MMMM")
    }
    @State private var day: Date?
    @State private var mine = false
    @State private var withPlans = false
    @State private var editingStage = false
    @State private var editingPlan: PersonalPlan?
    @State private var selectedEvent: ScheduleEvent?

    @State private var showingAddScheduleEvent = false
    @State private var eventToEdit: ScheduleEvent?
    @State private var eventToShift: ScheduleEvent?
    @State private var raceToControl: ScheduleEvent?

    // Пользовательские переопределения автоматического состояния дней.
    @State private var manuallyExpandedDays: Set<Date> = []
    @State private var manuallyCollapsedDays: Set<Date> = []

    @State private var showingFullToday = true
    
    @State private var showingSafetyCarPanel = false

    private var allSafetyCarPeriods: [SafetyCarPeriod] {
        storedSafetyCarPeriods.filter { $0.scheduleEvent?.stage === stage }
    }

    private var activeSafetyCarPeriod: SafetyCarPeriod? {
        allSafetyCarPeriods.first { $0.isActive }
    }

    private var pendingRedFlagRace: ScheduleEvent? {
        stage.scheduleEvents.first { race in
            race.isRace && race.status == "red_flag" &&
            storedInterruptions.contains {
                $0.raceID == race.notificationID && $0.outcomeRaw == "awaiting"
            }
        }
    }

    private func isProtectedRace(_ event: ScheduleEvent) -> Bool {
        storedInterruptions.contains {
            $0.raceID == event.notificationID ||
            $0.continuationRaceID == event.notificationID
        }
    }

    private var safetyCarDeploymentCount: Int {
        allSafetyCarPeriods.count
    }

    private var totalSafetyCarLaps: Int {
        allSafetyCarPeriods.reduce(0) { $0 + $1.lapCount }
    }

    // MARK: - Roles

    private var activeRoles: [Role] {
        allRoles.filter { $0.active }
    }

    // MARK: - Events

    private var sortedEvents: [ScheduleEvent] {
        stage.scheduleEvents.sorted {
            $0.plannedStart < $1.plannedStart
        }
    }

    private var visibleEvents: [ScheduleEvent] {
        sortedEvents.filter { !mine || SchedulePresentation.relevant($0, stage: stage) }
    }

    private var days: [Date] {
        let calendar = raceCalendar
        var result = Set(sortedEvents.map { calendar.startOfDay(for: $0.plannedStart) })
        if withPlans { result.formUnion(stage.plans.map { calendar.startOfDay(for: $0.start) }) }
        var date = calendar.startOfDay(for: stage.startDate)
        result.insert(calendar.startOfDay(for: stage.endDate))
        for _ in 0..<366 {
            if date > stage.endDate { break }
            result.insert(date)
            guard let tomorrow = calendar.date(byAdding: .day, value: 1, to: date) else { break }
            date = tomorrow
        }
        if let day { result.insert(day) }
        return result.sorted()
    }

    @ViewBuilder
    private func schedule(_ now: Date) -> some View {
        let calendar = raceCalendar
        let events = visibleEvents.filter { event in
            guard let day else { return true }
            return calendar.isDate(event.plannedStart, inSameDayAs: day) ||
                (event.plannedStart < day && SchedulePresentation.end(event) > day)
        }
        let plans = withPlans ? stage.plans.filter { plan in day.map { plan.covers($0, calendar: calendar) } ?? true } : []
        Section {
            if days.count > 1 {
                Picker("День", selection: $day) {
                    Text("Все дни").tag(Date?.none)
                    ForEach(days, id: \.self) { date in
                        Text(dayLabel(date)).tag(Optional(date))
                    }
                }
            }
            if !sortedEvents.isEmpty {
                Picker("Сессии", selection: $mine) {
                    Text("Все").tag(false)
                    Text("По участию").tag(true)
                }.pickerStyle(.segmented)
            }
            if !isTestDay && !stage.plans.isEmpty { Toggle("Показать личные события", isOn: $withPlans) }
        }
        if sortedEvents.isEmpty {
            ContentUnavailableView("Расписание пустое", systemImage: "calendar.badge.clock",
                                   description: Text("Для этапа пока нет расписания"))
        } else if events.isEmpty {
            Text("Нет сессий по выбранным условиям").foregroundStyle(.secondary)
        }
        if !plans.isEmpty {
            let rows = events.map { ($0.plannedStart, Optional($0), PersonalPlan?.none) } +
                plans.map { ($0.start, ScheduleEvent?.none, Optional($0)) }
            let ordered = rows.sorted { $0.0 < $1.0 }
            let groups = Dictionary(grouping: ordered) { calendar.startOfDay(for: $0.0) }
            ForEach(groups.keys.sorted(), id: \.self) { date in
                let items = groups[date] ?? []
                Section(dayLabel(date)) {
                    ForEach(items.indices, id: \.self) { i in
                        if let plan = items[i].2 {
                            Button { editingPlan = plan } label: { PlanSummary(plan: plan) }
                        } else if let event = items[i].1 {
                            eventButton(event, now: now, forceDimmed: false, groupTitle: event.groupID)
                        }
                    }
                }
            }
        } else if day != nil {
            Section { eventList(events, now: now, forceDimmed: false) }
        } else {
            let groups = Dictionary(grouping: events) { calendar.startOfDay(for: $0.plannedStart) }
            ForEach(groups.keys.sorted(), id: \.self) { date in
                daySection(date: date, events: groups[date] ?? [], now: now)
            }
        }
    }

    // MARK: - Schedule Groups

    private func normalizedGroupID(_ value: String?) -> String? {
        guard let value else { return nil }

        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func groupIsRace(
        groupID: String,
        events: [ScheduleEvent]
    ) -> Bool {
        events.contains { event in
            normalizedGroupID(event.groupID) == groupID && event.isRace
        }
    }

    // MARK: - Body

    var body: some View {
        ScrollViewReader { proxy in
        TimelineView(.periodic(from: .now, by: 1)) { context in
            List {
                Section {
                    Label(raceCalendar.timeZone.identifier + (displayMode == "track" && stage.scheduleTimeZoneIdentifier.flatMap(TimeZone.init(identifier:)) == nil ? " · по устройству" : ""), systemImage: "clock")
                        .font(.caption).foregroundStyle(.secondary)
                    if stage.isTesting {
                        TestingBadge(stage: stage)
                        if let info = stage.testInfo, let url = URL(string: info.source) {
                            Link("Источник календаря · проверено \(info.checked)", destination: url).font(.caption)
                        }
                        if stage.scheduleEvents.isEmpty {
                            Text("Даты подтверждены. Время сессий пока не указано.").font(.subheadline)
                        }
                    }
                    WeekendHeader(stage: stage, now: context.date, events: visibleEvents)
                    if !isTestDay, stage.officialSnapshot != nil {
                        ScheduleStatusLink(stage: stage)
                    }
                    if let series = stage.season?.championship, !isTestDay {
                        NavigationLink { ChampionshipDetailView(championship: series) } label: {
                            Label(series.name, systemImage: "flag.checkered")
                        }.accessibilityIdentifier("weekend.series")
                    } else { Text(stage.season?.championship?.name ?? "Серия не указана") }
                    if let circuit = stage.circuit {
                        NavigationLink { CircuitDetailView(circuit: circuit, preferred: stage.effectiveConfiguration) } label: {
                            Label([circuit.name, stage.effectiveConfiguration?.name, circuit.city]
                                .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "), systemImage: "road.lanes")
                        }.accessibilityIdentifier("weekend.track")
                    } else { Text("Автодром не указан").foregroundStyle(.secondary) }
                    NavigationLink { participation } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Моё участие").bold()
                            Text("Роль и персональное расписание").font(.caption).foregroundStyle(.secondary)
                            Text("\(stage.participationTitle) · Уведомления: \(stage.notificationMode.title)")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }.accessibilityIdentifier("weekend.role")
                }
                if !isTestDay { OfficialLinksSection(stage: stage) }
                Picker("Раздел", selection: $page) {
                    Text("Расписание").tag(0)
                    Text("Информация").tag(1)
                    if !isTestDay { Text("Мой план").tag(2) }
                }.pickerStyle(.segmented).listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
                if let race = pendingRedFlagRace {
                    Section {
                        Button {
                            raceToControl = race
                        } label: {
                            Label("КРАСНЫЙ ФЛАГ · \(race.groupID ?? race.title)",
                                  systemImage: "flag.fill")
                                .foregroundStyle(.red)
                        }
                    } footer: {
                        Text("Ожидается решение о продолжении гонки")
                    }
                }
                if !isTestDay && StewardRole.matches(stage) {
                    Section {
                        NavigationLink {
                            StewardIncidentListView(stage: stage)
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "checklist").font(.title2).foregroundStyle(.orange)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("Журнал КСК").fontWeight(.semibold)
                                    Text("Инциденты, задачи и решения · открыто \(stage.stewardIncidents.filter { $0.status != .decided }.count)")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
                if stage.myRole?.shortName
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .caseInsensitiveCompare("SC") == .orderedSame {

                    Section {
                        Button {
                            showingSafetyCarPanel = true
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "car.side.fill")
                                    .font(.title2)
                                    .foregroundStyle(
                                        activeSafetyCarPeriod == nil
                                        ? Color.secondary
                                        : Color.orange
                                    )

                                VStack(alignment: .leading, spacing: 3) {
                                    Text(
                                        activeSafetyCarPeriod == nil
                                        ? "Safety Car"
                                        : "SAFETY CAR АКТИВЕН"
                                    )
                                    .fontWeight(.semibold)
                                    .foregroundStyle(
                                        activeSafetyCarPeriod == nil
                                        ? Color.primary
                                        : Color.orange
                                    )

                                    if let activeSafetyCarPeriod {
                                        Text(
                                            "Текущий выезд: \(activeSafetyCarPeriod.lapCount) кр. · Всего: \(totalSafetyCarLaps) кр."
                                        )
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    } else if safetyCarDeploymentCount > 0 {
                                        Text(
                                            "Выездов: \(safetyCarDeploymentCount) · Кругов: \(totalSafetyCarLaps)"
                                        )
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    } else {
                                        Text("Статистика Safety Car")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }

                                Spacer()

                                Image(systemName: "chevron.right")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
                
                switch page {
                case 1: information
                case 2: WeekendPlan(stage: stage, day: day ?? stage.startDate)
                default: schedule(context.date)
                }
            }
            .listSectionSpacing(14)
        }
        .onAppear { if !isTestDay { Metrics.record(.weekend_open) } }
        .onChange(of: stage.scheduleUpdatedAt) { _, _ in day = nil }
        .onChange(of: raceCalendar.timeZone.identifier) { _, _ in day = nil }
        .navigationTitle(stage.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !isTestDay {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu { PlannerActions(stage: stage, compact: true) } label: {
                        Label("Календарь и подписки", systemImage: stage.inPlanner ? "bookmark.fill" : "bookmark")
                    }
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                if canScrollToNow {
                    Button("К сейчас") { scrollToNow(proxy) }
                }
            }
        }
        }
        .sheet(isPresented: $editingStage) { EditStageView(stage: stage) }
        .sheet(item: $editingPlan) { item in PlanEditor(existing: item, day: item.start) { _ in } }
        .confirmationDialog(selectedEvent?.title ?? "Сессия", isPresented: Binding(
            get: { selectedEvent != nil }, set: { if !$0 { selectedEvent = nil } }
        ), titleVisibility: .visible, presenting: selectedEvent) { event in
            Button("Изменить событие") { eventToEdit = event }
            if event.status == "scheduled" { Button("Перенести") { eventToShift = event } }
            Button("Закрыть", role: .cancel) {}
        }
        .sheet(isPresented: $showingAddScheduleEvent) {
            AddScheduleEventView(stage: stage)
        }
        .sheet(item: $eventToEdit) { event in
            EditScheduleEventView(event: event)
        }
        .sheet(item: $eventToShift) { event in
            ShiftScheduleView(event: event)
        }
        .sheet(item: $raceToControl) { event in
            RaceControlView(race: event)
        }
        .sheet(isPresented: $showingSafetyCarPanel) {
            SafetyCarPanelView(stage: stage)
        }
    }

    private var participation: some View {
        List {
            if !isTestDay { Section { PlannerActions(stage: stage) } }
            StageParticipationSection(stage: stage)

            Section("Уведомления") {
                Text("Время на экранах: \(raceCalendar.timeZone.identifier). Источник: \(stage.scheduleTimeZoneIdentifier ?? "часовой пояс не указан").")
                    .font(.caption).foregroundStyle(.secondary)
                StageAlertStatus(stage: stage, now: .now)
                HStack {
                    Text("Напоминания заранее")

                    Spacer()

                    Picker("", selection: notificationModeBinding) {
                        ForEach(StageNotificationMode.allCases, id: \.self) { mode in
                            Text(mode == .none ? "Выкл." : mode.title)
                                .tag(mode)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                }

                VStack(alignment: .leading, spacing: 10) {
                    Text("Напоминать за")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)

                    HStack(spacing: 12) {
                        reminderButton(
                            title: "10 мин",
                            isOn: stage.stageRemind10Minutes
                        ) {
                            stage.stageRemind10Minutes.toggle()
                            notificationSettingsChanged()
                        }

                        reminderButton(
                            title: "5 мин",
                            isOn: stage.stageRemind5Minutes
                        ) {
                            stage.stageRemind5Minutes.toggle()
                            notificationSettingsChanged()
                        }

                        reminderButton(
                            title: "1 мин",
                            isOn: stage.stageRemind1Minute
                        ) {
                            stage.stageRemind1Minute.toggle()
                            notificationSettingsChanged()
                        }

                        Spacer()
                    }
                    .disabled(stage.notificationMode == .none)
                    .opacity(stage.notificationMode == .none ? 0.35 : 1.0)
                }
                .padding(.vertical, 3)

                if stage.notificationMode == .myRole && !stage.isInterested {
                    Text("Чтобы получать напоминания по участию, выберите участие на этапе.")
                        .font(.caption).foregroundStyle(.orange)
                } else if stage.notificationMode != .none &&
                            !stage.stageRemind1Minute && !stage.stageRemind5Minutes && !stage.stageRemind10Minutes {
                    Text("Напоминания заранее выключены. Выберите интервал.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }

        }.navigationTitle("Моё участие")
    }

    @ViewBuilder
    private var information: some View {
        if !isTestDay { StageResources(stage: stage) }
        StageClassesSection(stage: stage)
        if !isTestDay { Button("Изменить этап", systemImage: "pencil") { editingStage = true } }
        if let circuit = stage.circuit {
            Section("Конфигурация этапа") {
                ConfigurationPicker(circuit: circuit, selection: Binding(
                    get: { stage.circuitConfiguration },
                    set: { value in
                        stage.circuitConfiguration = value
                        notificationSettingsChanged()
                    }
                ), showsSchemeLink: false)
            }
        }
        Section("Управление расписанием") {
            Button("Добавить событие", systemImage: "plus") { showingAddScheduleEvent = true }
            if !isTestDay {
                NavigationLink { StageScheduleFilesView(stage: stage) } label: {
                    Label("Обновление и файлы расписания", systemImage: "doc").accessibilityIdentifier("schedule.files")
                }
            }
            if SchedulePresentation.isSafetyCar(stage.myRole) || !allSafetyCarPeriods.isEmpty {
                NavigationLink { SafetyCarStatisticsView(stage: stage) } label: {
                    Label("Статистика SC за этап", systemImage: "chart.bar")
                }
            }
        }
        RaceWeekendSection(stage: stage)
    }

    // MARK: - Notification Mode Binding

    private var notificationModeBinding: Binding<StageNotificationMode> {
        Binding(
            get: { stage.notificationMode },
            set: { newMode in
                stage.notificationMode = newMode
                notificationSettingsChanged()
            }
        )
    }

    // MARK: - Reminder Button

    @ViewBuilder
    private func reminderButton(
        title: String,
        isOn: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                Text(title)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .font(.subheadline)
            .fontWeight(isOn ? .semibold : .regular)
            .foregroundStyle(isOn ? Color.orange : Color.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background {
                Capsule()
                    .fill(
                        isOn
                        ? Color.orange.opacity(0.12)
                        : Color.secondary.opacity(0.08)
                    )
            }
        }
        .buttonStyle(.plain)
    }

    // MARK: - Notification Settings Changed

    private func notificationSettingsChanged() {
        do {
            try modelContext.save()

            Task {
                await NotificationManager.shared.rescheduleNotifications(for: stage)
                PhoneWatchConnectivityManager.shared.send(stage: stage)
            }
        } catch {
            print("Ошибка сохранения настроек уведомлений: \(error)")
        }
    }

    // MARK: - Day Section

    @ViewBuilder
    private func daySection(
        date: Date,
        events: [ScheduleEvent],
        now: Date
    ) -> some View {
        let calendar = raceCalendar
        let day = calendar.startOfDay(for: date)
        let today = calendar.startOfDay(for: now)

        let isPastDay = day < today ||
            (day == today && !events.isEmpty && events.allSatisfy { isPast($0, now: now) })
        let isToday = calendar.isDate(day, inSameDayAs: today)
        let hasMyEvents = dayHasMyEvents(events)

        let isIrrelevantDay =
            stage.isInterested &&
            !hasMyEvents

        let shouldAutoCollapse =
            isPastDay ||
            isIrrelevantDay

        let isManuallyExpanded = manuallyExpandedDays.contains(day)
        let isManuallyCollapsed = manuallyCollapsedDays.contains(day)

        let isCollapsed =
            isManuallyCollapsed ||
            (shouldAutoCollapse && !isManuallyExpanded)

        if isCollapsed {
            Section {
                Button {
                    expandDay(day)
                } label: {
                    collapsedDayRow(
                        date: day,
                        events: events
                    )
                }
                .buttonStyle(.plain)
            }
        } else if isToday {
            Section {
                let visible =
                    showingFullToday
                    ? events
                    : compactTodayEvents(events, now: now)

                eventList(
                    visible,
                    now: now,
                    forceDimmed: false
                )

                if visible.count < events.count {
                    Button {
                        showingFullToday = true
                    } label: {
                        centeredAction(
                            "Показать весь день",
                            systemImage: "chevron.down"
                        )
                    }
                    .buttonStyle(.plain)
                } else if showingFullToday {
                    Button {
                        showingFullToday = false
                    } label: {
                        centeredAction(
                            "Только предстоящие",
                            systemImage: "chevron.up"
                        )
                    }
                    .buttonStyle(.plain)
                }

            } header: {
                dayHeader(
                    date: day,
                    isToday: true
                ) {
                    collapseDay(day)
                }
            }
        } else {
            Section {
                eventList(
                    events,
                    now: now,
                    forceDimmed: isIrrelevantDay
                )

                Button {
                    collapseDay(day)
                } label: {
                    centeredAction(
                        "Свернуть день",
                        systemImage: "chevron.up"
                    )
                }
                .buttonStyle(.plain)
            } header: {
                dayHeader(
                    date: day,
                    isToday: false
                ) {
                    collapseDay(day)
                }
            }
        }
    }

    // MARK: - Day Has My Events

    private func dayHasMyEvents(_ events: [ScheduleEvent]) -> Bool {
        guard stage.isInterested else {
            return true
        }

        return events.contains {
            requiresMyRole($0)
        }
    }

    // MARK: - Collapsed Day

    @ViewBuilder
    private func collapsedDayRow(
        date: Date,
        events: [ScheduleEvent]
    ) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(
                    dayLabel(date)
                )
                .font(.headline)
                .foregroundStyle(.primary)

                HStack(
                    spacing: 6
                ) {
                    
                    if let myRole = stage.myRole {
                        
                        let myEvents =
                            events.filter {
                                requiresMyRole($0)
                            }
                        
                        if myEvents.isEmpty {
                            
                            Text(
                                "Нет активностей для \(shortRoleName(myRole))"
                            )
                            
                        } else {
                            
                            Text(
                                "\(myEvents.count) для \(shortRoleName(myRole))"
                            )
                        }
                        
                    } else {
                        
                        Text(
                            eventCountText(
                                events.count
                            )
                        )
                    }
                    
                    let races =
                        raceCount(
                            in: events
                        )
                    
                    if races > 0 {
                        
                        Text("·")
                        
                        Text(
                            raceCountText(
                                races
                            )
                        )
                    }
                }
                .font(.caption)
                .foregroundStyle(.tertiary)
            }

            Spacer()

            Image(systemName: "chevron.down")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 3)
    }

    // MARK: - Day Header

    @ViewBuilder
    private func dayHeader(
        date: Date,
        isToday: Bool,
        onCollapse: @escaping () -> Void
    ) -> some View {
        
        HStack {
            
            VStack(alignment: .leading, spacing: 2) {
                Text(dayLabel(date))
                if let interval = dayInterval(date) {
                    Text(interval).font(.caption).foregroundStyle(.secondary)
                }
            }
            
            if isToday {
                
                Text("·")
                
                Text("СЕГОДНЯ")
                    .fontWeight(.semibold)
            }
            
            Spacer()
            
            Button {
                onCollapse()
            } label: {
                
                Image(
                    systemName:
                        "chevron.up.circle"
                )
                .font(.body)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
        }
    }

    private func dayInterval(_ date: Date) -> String? {
        let events = stage.scheduleEvents.filter {
            raceCalendar.isDate($0.plannedStart, inSameDayAs: date)
        }
        guard let first = events.map(\.plannedStart).min(),
              let last = events.max(by: {
                  SchedulePresentation.end($0) < SchedulePresentation.end($1)
              }) else { return nil }
        return "\(displayTime(first))–\(displayTime(SchedulePresentation.end(last)))"
    }
    // MARK: - Today Compact List

    private func compactTodayEvents(_ events: [ScheduleEvent], now: Date) -> [ScheduleEvent] {
        events.filter { !isPast($0, now: now) }
    }

    private func scrollToNow(_ proxy: ScrollViewProxy) {
        guard canScrollToNow else { return }
        page = 0
        day = nil
        let now = Date()
        let today = raceCalendar.startOfDay(for: now)
        manuallyCollapsedDays.remove(today)
        manuallyExpandedDays.insert(today)
        showingFullToday = true
        let relevant = SchedulePresentation.events(stage)
        let target = SchedulePresentation.current(relevant, now: now)
            ?? relevant.first { $0.plannedStart > now }
        guard let target else { return }
        let day = raceCalendar.startOfDay(for: target.plannedStart)
        manuallyCollapsedDays.remove(day)
        manuallyExpandedDays.insert(day)
        // Wait for the expanded section to enter the view tree, then move once.
        Task { @MainActor in
            await Task.yield()
            withAnimation { proxy.scrollTo(target.notificationID, anchor: .top) }
        }
    }

    private func appendUnique(
        _ events: [ScheduleEvent],
        to result: inout [ScheduleEvent]
    ) {
        for event in events {
            if !result.contains(where: { $0 === event }) {
                result.append(event)
            }
        }
    }

    // MARK: - Day Expansion

    private func expandDay(_ date: Date) {
        let day = raceCalendar.startOfDay(for: date)

        manuallyCollapsedDays.remove(day)
        manuallyExpandedDays.insert(day)
    }

    private func collapseDay(_ date: Date) {
        let day = raceCalendar.startOfDay(for: date)

        manuallyExpandedDays.remove(day)
        manuallyCollapsedDays.insert(day)
    }

    // MARK: - Event List

    @ViewBuilder
    private func eventList(
        _ events: [ScheduleEvent],
        now: Date,
        forceDimmed: Bool
    ) -> some View {
        ForEach(events.indices, id: \.self) { index in
            let event = events[index]
            let groupID = normalizedGroupID(event.groupID)

            let previousGroupID: String? =
                index > events.startIndex
                ? normalizedGroupID(events[index - 1].groupID)
                : nil

            let nextGroupID: String? =
                index < events.index(before: events.endIndex)
                ? normalizedGroupID(events[index + 1].groupID)
                : nil

            let showsGroupHeader =
                groupID != nil &&
                groupID != previousGroupID

            let closesGroup =
                groupID != nil &&
                groupID != nextGroupID

            let raceGroup =
                groupID.map {
                    groupIsRace(
                        groupID: $0,
                        events: events
                    )
                } ?? false

            eventButton(
                event,
                now: now,
                forceDimmed: forceDimmed,
                groupTitle: showsGroupHeader ? groupID : nil,
                groupIsRace: raceGroup,
                isGroupEnd: closesGroup
            )
        }
    }

    // MARK: - Event Button

    @ViewBuilder
    private func eventButton(
        _ event: ScheduleEvent,
        now: Date,
        forceDimmed: Bool,
        groupTitle: String? = nil,
        groupIsRace: Bool = false,
        isGroupEnd: Bool = false
    ) -> some View {
        Button {
            if event.isRace && storedInterruptions.contains(where: { $0.raceID == event.notificationID }) {
                raceToControl = event
            }
            else { selectedEvent = event }
        } label: {
            eventRow(
                event,
                now: now,
                forceDimmed: forceDimmed,
                groupTitle: groupTitle,
                groupIsRace: groupIsRace,
                isGroupEnd: isGroupEnd
            )
        }
        .buttonStyle(.plain)
        .id(event.notificationID)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if event.isRace && event.plannedStart <= .now &&
                (event.status == "scheduled" || event.status == "red_flag") {
                Button {
                    raceToControl = event
                } label: {
                    Label("Красный флаг", systemImage: "flag.fill")
                }
                .tint(.red)
            }
            if !isProtectedRace(event) && !event.safetyCarPeriods.contains(where: \.isActive) {
                Button(role: .destructive) {
                    deleteEvent(event)
                } label: {
                    Label("Удалить", systemImage: "trash")
                }
            }

            if !isProtectedRace(event) {
                Button {
                    eventToEdit = event
                } label: {
                    Label("Изменить", systemImage: "pencil")
                }
            }

            if event.status == "scheduled" {
                Button {
                    eventToShift = event
                } label: {
                    Label("Сдвинуть", systemImage: "clock.arrow.circlepath")
                }
                .tint(.orange)
            }
        }
    }

    // MARK: - Centered Action

    @ViewBuilder
    private func centeredAction(
        _ title: String,
        systemImage: String
    ) -> some View {
        HStack {
            Spacer()

            Label(
                title,
                systemImage: systemImage
            )
            .font(.footnote)
            .foregroundStyle(.secondary)

            Spacer()
        }
        .padding(.vertical, 3)
    }

    // MARK: - Role Binding

    private var roleBinding: Binding<Role?> {
        Binding(
            get: {
                stage.myRole
            },
            set: { newRole in
                stage.myRole = newRole

                manuallyExpandedDays = []
                manuallyCollapsedDays = []
                showingFullToday = false

                do {
                    try modelContext.save()

                    Task {
                        await NotificationManager.shared
                            .rescheduleNotifications(for: stage)

                        PhoneWatchConnectivityManager.shared
                            .send(stage: stage)
                    }
                } catch {
                    print("Ошибка сохранения моей роли: \(error)")
                }
            }
        )
    }

    // MARK: - Event Row

    @ViewBuilder
    private func eventRow(
        _ event: ScheduleEvent,
        now: Date,
        forceDimmed: Bool,
        groupTitle: String?,
        groupIsRace: Bool,
        isGroupEnd: Bool
    ) -> some View {
        let personal = requiresMyRole(event)
        let foreign = forceDimmed || (stage.isInterested && !personal)

        let current = !foreign && isCurrent(event, now: now)

        VStack(alignment: .leading, spacing: 6) {
            if let groupTitle = groupTitle ?? (current ? SchedulePresentation.groupTitle(event) : nil) {
                sessionGroupHeader(
                    title: groupTitle,
                    isRace: groupIsRace
                )
            }

            HStack(
                alignment: .top,
                spacing: foreign ? 10 : 14
            ) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(
                        displayTime(
                            event.plannedStart
                        )
                    )
                    .font(foreign ? .subheadline : .headline)
                    .fontWeight(personal ? .semibold : .regular)
                    .monospacedDigit()
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .foregroundStyle(
                        personal
                        ? Color.orange
                        : (foreign ? Color.secondary : Color.primary)
                    )

                    if event.plannedDuration > 10 {
                        Text(
                            displayTime(
                                eventEnd(event)
                            )
                        )
                        .font(.caption2)
                        .monospacedDigit()
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                        .foregroundStyle(foreign ? .tertiary : .secondary)
                    }

                    if event.isRace {
                        Text("ГОНКА")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(Color.orange)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background {
                                Capsule()
                                    .fill(Color.orange.opacity(0.12))
                            }
                            .fixedSize()
                    }
                }
                .fixedSize(horizontal: true, vertical: false)
                .frame(width: timeColumnWidth, alignment: .leading)

                VStack(
                    alignment: .leading,
                    spacing: foreign ? 3 : 5
                ) {
                    if let interruption = storedInterruptions.first(where: {
                        $0.raceID == event.notificationID
                    }) {
                        let detail = interruption.outcomeRaw == "resumed"
                            ? "Продолжена отдельной частью"
                            : (interruption.outcomeRaw == "ended" ? "Гонка завершена" : "Ожидается решение")
                        Label("КРАСНЫЙ ФЛАГ · \(detail)", systemImage: "flag.fill")
                            .font(.caption2)
                            .foregroundStyle(.red)
                        if interruption.plannedLaps > 0 && interruption.outcomeRaw != "awaiting" {
                            Text("Пройдено \(interruption.completedLaps) из \(interruption.plannedLaps) кр.")
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    if event.status == "red_flag" && !isProtectedRace(event) {
                        Label("КРАСНЫЙ ФЛАГ", systemImage: "flag.fill")
                            .font(.caption2)
                            .foregroundStyle(.red)
                    }
                    if event.status == "officialCancelled" {
                        Label("Отменено", systemImage: "xmark.circle").font(.caption).foregroundStyle(.red)
                    }
                    if event.status == "finished" && !isProtectedRace(event) {
                        Label("Завершено вручную", systemImage: "checkmark.circle.fill")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    if current {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(.green)
                                .frame(width: 6, height: 6)

                            Text("СЕЙЧАС")
                                .font(.caption2)
                                .fontWeight(.semibold)

                            Text("·")
                                .font(.caption2)

                            Text(
                                remainingTimeText(
                                    event: event,
                                    now: now
                                )
                            )
                            .font(.caption2)
                        }
                        .foregroundStyle(.green)
                    }

                    HStack(
                        alignment: .firstTextBaseline,
                        spacing: 7
                    ) {
                        Text(event.title)
                            .font(foreign ? .subheadline : .headline)
                            .fontWeight(personal ? .semibold : .regular)
                            .foregroundStyle(
                                personal
                                ? Color.orange
                                : (foreign ? Color.secondary : Color.primary)
                            )
                            .multilineTextAlignment(.leading)

                        Spacer(minLength: 6)

                        if event.plannedDuration > 0 {
                            Text(durationText(event.plannedDuration))
                                .font(foreign ? .caption2 : .caption)
                                .foregroundStyle(.tertiary)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                    }

                    let classes = classesText(for: event)
                    let roles = rolesText(for: event)

                    if !classes.isEmpty || !roles.isEmpty {
                        HStack(
                            alignment: .firstTextBaseline,
                            spacing: 8
                        ) {
                            if !classes.isEmpty {
                                HStack(spacing: 4) {
                                    Image(systemName: "car.2")
                                    Text(classes)
                                        .lineLimit(1)
                                }
                            }

                            Spacer(minLength: 8)

                            if !roles.isEmpty {
                                HStack(spacing: 4) {
                                    Image(systemName: "person.2")
                                    Text(roles)
                                        .lineLimit(1)
                                }
                            }
                        }
                        .font(foreign ? .caption2 : .caption)
                        .foregroundStyle(foreign ? .tertiary : .secondary)
                    }
                }
            }
        }
        .padding(.vertical, foreign ? 0 : 2)
        .opacity(foreign || event.status == "finished" ? 0.58 : 1.0)
        .padding(
            .leading,
            normalizedGroupID(event.groupID) != nil ? 9 : 0
        )
        .padding(.bottom, isGroupEnd ? 5 : 0)
        .overlay(alignment: .leading) {
            if normalizedGroupID(event.groupID) != nil {
                Capsule()
                    .fill(Color.orange.opacity(0.55))
                    .frame(width: 3)
            }
        }
    }

    // MARK: - Session Group Header

    @ViewBuilder
    private func sessionGroupHeader(
        title: String,
        isRace: Bool
    ) -> some View {
        HStack(alignment: .center, spacing: 8) {
            Text(title)
                .font(.caption)
                .fontWeight(.semibold)
                .foregroundStyle(
                    isRace ? Color.orange : Color.secondary
                )

            Spacer(minLength: 8)

        }
    }

    // MARK: - Race Count

    private func raceCount(
        in events: [ScheduleEvent]
    ) -> Int {
        var groupIDs: Set<String> = []
        var standaloneRaces = 0

        for event in events where event.isRace {
            if let groupID = normalizedGroupID(event.groupID) {
                groupIDs.insert(groupID)
            } else {
                standaloneRaces += 1
            }
        }

        return groupIDs.count + standaloneRaces
    }

    // MARK: - Current

    private func isCurrent(
        _ event: ScheduleEvent,
        now: Date
    ) -> Bool {
        SchedulePresentation.current([event], now: now) != nil
    }

    // MARK: - Past

    private func isPast(
        _ event: ScheduleEvent,
        now: Date
    ) -> Bool {
        if event.status != "scheduled" {
            return true
        }

        if event.plannedDuration == 0 {
            return now >= event.plannedStart
        }

        return now >= eventEnd(event)
    }

    // MARK: - Remaining

    private func remainingTimeText(
        event: ScheduleEvent,
        now: Date
    ) -> String {
        let end = eventEnd(event)
        let seconds = end.timeIntervalSince(now)

        let minutes =
            max(
                0,
                Int(ceil(seconds / 60))
            )

        if minutes == 0 {
            return "заканчивается сейчас"
        }

        if minutes < 60 {
            return "ещё \(minutes) мин"
        }

        let hours = minutes / 60
        let remainingMinutes = minutes % 60

        if remainingMinutes == 0 {
            return "ещё \(hours) ч"
        }

        return "ещё \(hours) ч \(remainingMinutes) мин"
    }

    // MARK: - Role

    private var canScrollToNow: Bool {
        let now = Date()
        return SchedulePresentation.events(stage).contains {
            raceCalendar.isDate($0.plannedStart, inSameDayAs: now) &&
            (SchedulePresentation.current([$0], now: now) != nil || $0.plannedStart > now)
        }
    }

    private func requiresMyRole(_ event: ScheduleEvent) -> Bool {
        stage.isInterested && SchedulePresentation.relevant(event, stage: stage)
    }

    // MARK: - Event End

    private func eventEnd(
        _ event: ScheduleEvent
    ) -> Date {
        SchedulePresentation.end(event)
    }

    // MARK: - Role Display

    private func roleDisplayName(
        _ role: Role
    ) -> String {
        if role.shortName.isEmpty {
            return role.name
        }

        return "\(role.name) (\(role.shortName))"
    }

    private func shortRoleName(
        _ role: Role
    ) -> String {
        role.shortName.isEmpty
            ? role.name
            : role.shortName
    }

    // MARK: - Classes

    private func classesText(
        for event: ScheduleEvent
    ) -> String {
        event.eventClasses
            .compactMap { $0.raceClass }
            .map {
                $0.shortName.isEmpty
                ? $0.name
                : $0.shortName
            }
            .sorted()
            .joined(separator: " · ")
    }

    // MARK: - Roles

    private func rolesText(
        for event: ScheduleEvent
    ) -> String {
        event.eventRoles
            .compactMap { $0.role }
            .map {
                $0.shortName.isEmpty
                ? $0.name
                : $0.shortName
            }
            .sorted()
            .joined(separator: " · ")
    }

    // MARK: - Duration

    private func durationText(
        _ minutes: Int
    ) -> String {
        if minutes < 60 {
            return "\(minutes) мин"
        }

        let hours = minutes / 60
        let remainingMinutes = minutes % 60

        if remainingMinutes == 0 {
            return "\(hours) ч"
        }

        return "\(hours) ч \(remainingMinutes) мин"
    }

    // MARK: - Event Count Text

    private func eventCountText(
        _ count: Int
    ) -> String {
        
        let mod100 =
            count % 100
        
        let mod10 =
            count % 10
        
        if mod100 >= 11
            &&
            mod100 <= 14 {
            
            return
                "\(count) событий"
        }
        
        if mod10 == 1 {
            
            return
                "\(count) событие"
        }
        
        if mod10 >= 2
            &&
            mod10 <= 4 {
            
            return
                "\(count) события"
        }
        
        return
            "\(count) событий"
    }
    
    // MARK: - Race Count Text

    private func raceCountText(
        _ count: Int
    ) -> String {
        let mod100 = count % 100
        let mod10 = count % 10

        if mod100 >= 11 && mod100 <= 14 {
            return "\(count) гонок"
        }

        switch mod10 {
        case 1:
            return "\(count) гонка"

        case 2...4:
            return "\(count) гонки"

        default:
            return "\(count) гонок"
        }
    }

    // MARK: - Delete

    private func deleteEvent(
        _ event: ScheduleEvent
    ) {
        guard !isProtectedRace(event), !event.safetyCarPeriods.contains(where: \.isActive) else { return }
        let trackIDs = event.safetyCarPeriods.compactMap(\.localTrackID)
        let notification = event.notificationID
        RemovalJournal.enqueue(trackIDs, in: modelContext)
        modelContext.delete(event)

        do {
            try modelContext.save()
            NotificationManager.shared.removeNotifications(id: notification)
            if !RemovalJournal.retry(modelContext) { print(RemovalJournal.pendingMessage) }
            PhoneWatchConnectivityManager.shared.send(stage: stage)
        } catch {
            modelContext.rollback()
            print("Ошибка удаления события: \(error)")
        }
    }
    private func displayTime(
        _ date: Date
    ) -> String {
        let seconds =
            raceCalendar.component(
                .second,
                from: date
            )

        let formatter = DateFormatter()
        formatter.timeZone = raceCalendar.timeZone
        formatter.locale =
            Locale(identifier: "ru_RU")
        formatter.dateFormat =
            seconds == 0
                ? "HH:mm"
                : "HH:mm:ss"

        return formatter.string(
            from: date
        )
    }

}


/// System authorization, eligibility at the start and advance reminders are independent.
/// Eligibility is not a promise of delivery or an estimate of the Watch queue.
struct StageAlertStatus: View {
    @Environment(\.scenePhase) private var phase
    @State private var authorization: UNAuthorizationStatus?
    let stage: Stage
    let now: Date

    @MainActor static func startSummary(for stage: Stage, now: Date) -> String {
        guard stage.explicitParticipation != .unspecified else { return "Выкл. без явного участия" }
        if stage.scheduleEvents.contains(where: { $0.isRace && $0.status == "red_flag" }) {
            return "Пауза до снятия красного флага"
        }
        let eligible = stage.scheduleEvents.contains {
            $0.plannedStart > now && NotificationManager.shared.spectatorStartEnabled(for: $0, stage: stage)
        }
        return eligible ? "По участию" : "Нет подходящих стартов впереди"
    }

    private var permission: String {
        switch authorization {
        case .authorized: return "Разрешены"
        case .denied: return "Запрещены в настройках"
        case .provisional: return "Тихие уведомления"
        case .ephemeral: return "Временно разрешены"
        case .notDetermined: return "Разрешение не запрошено"
        case nil: return "Проверка…"
        @unknown default: return "Неизвестно"
        }
    }

    var body: some View {
        if let warning = stage.publicationWarning {
            Text("\(warning). Официальные уведомления приостановлены.").foregroundStyle(.orange)
        }
        LabeledContent("Уведомления iPhone", value: permission)
            .foregroundStyle(authorization == .denied ? Color.orange : Color.primary)
            .task(id: phase) {
                guard phase == .active else { return }
                let settings = await UNUserNotificationCenter.current().notificationSettings()
                authorization = settings.authorizationStatus
            }
        LabeledContent("В момент старта гонок и квалификаций", value: Self.startSummary(for: stage, now: now))
    }
}
