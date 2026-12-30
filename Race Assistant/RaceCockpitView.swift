import SwiftUI

enum CockpitSize: String, CaseIterable {
    case standard = "16:9", compact = "4:3", wide = "21:9"
    var ratio: CGFloat {
        switch self { case .standard: 16 / 9; case .compact: 4 / 3; case .wide: 21 / 9 }
    }
}

struct RaceCockpitView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var lab: CockpitLab?
    @State private var size = CockpitSize.standard
    @State private var controls = false
    @State private var schedule = false
    @State private var failed = false
    @State private var script = CockpitScenario.standard
    @State private var selection = CockpitScenario.standard
    @State private var step = 0
    @State private var last = ""

    static var available: Bool {
        #if DEBUG || targetEnvironment(simulator)
        true
        #else
        Bundle.main.appStoreReceiptURL?.lastPathComponent == "sandboxReceipt"
        #endif
    }

    var body: some View {
        VStack(spacing: 4) {
            if let lab {
                HStack(spacing: 12) {
                    Button { lab.close(); dismiss() } label: { Image(systemName: "xmark").frame(width: 44, height: 44) }
                        .accessibilityLabel("Закрыть симулятор").accessibilityIdentifier("cockpit.close")
                    Picker("Экран", selection: $size) {
                        ForEach(CockpitSize.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.segmented).frame(maxWidth: 250)
                    Spacer(minLength: 0)
                    Button { lab.playing.toggle() } label: {
                        Image(systemName: lab.playing ? "pause.fill" : "play.fill").frame(width: 44, height: 44)
                    }.accessibilityLabel(lab.playing ? "Пауза" : "Запустить время")
                    Button { controls = true } label: {
                        Label("Панель", systemImage: "slider.horizontal.3").frame(minHeight: 44)
                    }.accessibilityIdentifier("cockpit.panel")
                }.font(.headline)
                GeometryReader { proxy in
                    let width = min(proxy.size.width, proxy.size.height * size.ratio)
                    let height = width / size.ratio
                    ScrollView {
                        CockpitDisplay(lab: lab, schedule: $schedule)
                            .frame(width: width, height: max(height, 260))
                    }
                    .scrollDisabled(height >= 260)
                    .frame(width: width, height: max(height, 260))
                    .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
                    .overlay(RoundedRectangle(cornerRadius: 18).stroke(.secondary.opacity(0.25)))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                if !last.isEmpty {
                    HStack {
                        Text("\(script.rawValue) · \(step)/\(script.steps.count) · \(last)").lineLimit(1)
                        if step < script.steps.count {
                            Button("Дальше") { advanceScript(all: false) }.buttonStyle(.bordered)
                        }
                    }.font(.subheadline)
                }
            } else if failed {
                ContentUnavailableView("Не удалось открыть RATS", systemImage: "exclamationmark.triangle")
                Button("Закрыть") { dismiss() }
            } else { ProgressView("Тестовый кокпит") }
        }
        .padding(.horizontal, 10)
        .background(Color(uiColor: .systemGroupedBackground))
        .task { if lab == nil { reset() } }
        .task(id: lab?.playing) {
            guard let lab, lab.playing else { return }
            let clock = ContinuousClock()
            var previous = clock.now
            while !Task.isCancelled && lab.playing {
                do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
                let instant = clock.now
                let interval = previous.duration(to: instant).components
                previous = instant
                lab.tick(Double(interval.seconds) + Double(interval.attoseconds) / 1e18)
            }
        }
        .onChange(of: scenePhase) { _, phase in if phase != .active { lab?.playing = false } }
        .onDisappear { lab?.close(); lab = nil }
        .sheet(isPresented: $controls) {
            if let lab {
                CockpitControls(lab: lab, script: $selection) { mode in
                    controls = false
                    reset()
                    if let mode {
                        script = selection
                        advanceScript(all: mode)
                    }
                }
            }
        }
        .sheet(isPresented: $schedule) {
            if let lab { CockpitSchedule(lab: lab) }
        }
    }

    private func reset() {
        lab?.close()
        lab = try? CockpitLab()
        failed = lab == nil
        step = 0
        last = ""
    }

    private func advanceScript(all: Bool) {
        guard let lab else { return }
        lab.playing = false
        let steps = script.steps
        while step < steps.count {
            last = lab.perform(steps[step])
            step += 1
            if !all { break }
        }
    }
}

private struct CockpitDisplay: View {
    let lab: CockpitLab
    @Binding var schedule: Bool
    @State private var cancel = false
    @Environment(\.colorScheme) private var theme
    private var accent: Color {
        if lab.active == nil { return .blue }
        return theme == .dark ? .mint : Color(red: 0.02, green: 0.40, blue: 0.38)
    }
    private func duration(_ seconds: Double) -> String {
        let t = Int(seconds)
        return String(format: "%02d:%02d:%02d", t / 3600, t / 60 % 60, t % 60)
    }

    var body: some View {
        GeometryReader { proxy in
            let roomy = proxy.size.width > 475
            let unit = min(23, max(13, proxy.size.height / 23))
            let timeline = lab.timeline
            VStack(spacing: 6) {
                HStack(spacing: 8) {
                    Text("ТЕСТ").fontWeight(.black).padding(.horizontal, 7).padding(.vertical, 4)
                        .background(.yellow, in: Capsule()).foregroundStyle(.black)
                    Text(lab.stage.name).lineLimit(1).minimumScaleFactor(0.7)
                    Spacer(minLength: 0)
                    Image(systemName: lab.connected ? (lab.delayed ? "clock.badge" : "link") : "wifi.slash")
                    Text(lab.connected ? (lab.delayed ? "Задержка" : "Связь") : "Офлайн")
                    Text(RaceClock.time(lab.now)).monospacedDigit().bold()
                }.font(.system(size: unit, weight: .medium))
                Divider()
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text(lab.crew.rawValue).font(.system(size: unit * 1.65, weight: .black, design: .rounded))
                            Text(lab.active == nil ? "ОЖИДАНИЕ" : "НА ВЫЕЗДЕ")
                                .font(.system(size: unit, weight: .bold)).foregroundStyle(accent)
                        }
                        Text("ПО РАСПИСАНИЮ").font(.system(size: unit * 0.8, weight: .bold)).foregroundStyle(.secondary)
                        if let current = timeline.current {
                            Text(current.title).fontWeight(.semibold)
                            Text("До конца · " + RaceClock.countdown(until: SchedulePresentation.end(current), now: lab.now))
                        } else { Text("Нет текущей сессии") }
                        if let next = timeline.next {
                            Text("Далее · \(next.title)").foregroundStyle(.secondary)
                            Text("Через " + RaceClock.countdown(until: next.plannedStart, now: lab.now))
                        } else { Text("Далее сессий нет").foregroundStyle(.secondary) }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    if roomy, let layout = lab.stage.effectiveConfiguration, let data = layout.schemeData {
                        CircuitSchemePreview(data: data, mime: layout.schemeMIMEType ?? "image/png")
                            .frame(width: proxy.size.width * 0.26, height: proxy.size.height * 0.40)
                    }
                    VStack(alignment: .trailing, spacing: 5) {
                        Text(duration(lab.active?.seconds(lab.now) ?? 0))
                            .font(.system(size: unit * 1.65, weight: .bold, design: .monospaced))
                        Text(lab.gps.reading.map { lab.gps.status + ($0 > 0 ? " · движение" : " · стоянка") } ?? lab.gps.status)
                            .foregroundStyle(lab.gps.reading == nil ? Color.orange : Color.secondary)
                        if lab.crew != .MC {
                            Text((lab.crew == .SC ? "Нейтрализация" : "Прогрев") + " · \(lab.active?.laps ?? 0)")
                        }
                        Text(String(format: "%.2f км", (lab.active?.meters(lab.gps) ?? 0) / 1000))
                    }
                }
                .font(.system(size: unit)).lineLimit(1).minimumScaleFactor(0.7)
                .frame(maxHeight: .infinity)
                HStack {
                    Text("Всего · \(lab.history.count)")
                    if lab.crew != .MC { Text("Круги · \(lab.totalLaps)") }
                    Text(duration(lab.totalSeconds)).monospacedDigit()
                    Text(String(format: "%.2f км", lab.totalMeters / 1000))
                }.font(.system(size: unit, weight: .medium)).minimumScaleFactor(0.7).lineLimit(1)
                HStack(spacing: 8) {
                    Button { schedule = true } label: {
                        Image(systemName: "calendar").frame(minWidth: 44, minHeight: 44)
                    }.accessibilityLabel("Расписание и схема").accessibilityIdentifier("cockpit.schedule")
                    if lab.active == nil {
                        Button { lab.start() } label: {
                            Text("Начать выезд").frame(maxWidth: .infinity, minHeight: 44)
                        }.buttonStyle(.borderedProminent).disabled(lab.session == nil).accessibilityIdentifier("cockpit.start")
                    } else {
                        if lab.crew != .MC {
                            Button { lab.lap(-1) } label: { Text("−1").frame(minWidth: 44, minHeight: 44) }
                                .accessibilityIdentifier("cockpit.minus")
                            Button { lab.lap(1) } label: { Text("+ круг").frame(maxWidth: .infinity, minHeight: 44) }
                                .buttonStyle(.borderedProminent).accessibilityIdentifier("cockpit.lap")
                        }
                        Button { lab.finish() } label: { Text("Финиш").frame(maxWidth: .infinity, minHeight: 44) }
                            .accessibilityIdentifier("cockpit.finish")
                        Button { cancel = true } label: {
                            Image(systemName: "xmark.circle").frame(minWidth: 44, minHeight: 44)
                        }.accessibilityLabel("Отменить выезд")
                    }
                }.font(.headline).buttonStyle(.bordered).tint(accent).lineLimit(1).minimumScaleFactor(0.7)
            }
            .padding(10)
            .confirmationDialog("Отменить тестовый выезд?", isPresented: $cancel, titleVisibility: .visible) {
                Button("Отменить выезд", role: .destructive) { lab.finish(cancel: true) }
            }
        }
    }
}

private struct CockpitSchedule: View {
    let lab: CockpitLab
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List {
                Section("Тест · \(lab.stage.circuit?.name ?? "Без трассы")") {
                    if let layout = lab.stage.effectiveConfiguration, let data = layout.schemeData {
                        Text(layout.name)
                        CircuitSchemePreview(data: data, mime: layout.schemeMIMEType ?? "image/png").frame(height: 180)
                    } else { Text("Локальная схема не назначена") }
                }
                Section("По расписанию · \(lab.crew.rawValue)") {
                    if lab.schedule.isEmpty { Text("Нет расписания") }
                    ForEach(lab.schedule) { event in
                        VStack(alignment: .leading) {
                            Text("\(RaceClock.time(event.plannedStart)) · \(event.title)")
                            if let label = CarPlaySceneDelegate.statusLabel(event) { Text(label).font(.caption) }
                            if lab.timeline.current === event { Text("Сейчас по плану").foregroundStyle(.teal) }
                        }.foregroundStyle(SchedulePresentation.relevant(event, stage: lab.stage) ? Color.primary : .secondary)
                    }
                }
                Section("Тестовые выезды · \(lab.crew.rawValue)") {
                    ForEach(lab.history.indices, id: \.self) { i in
                        let run = lab.history[i]
                        VStack(alignment: .leading) {
                            Text(run.event.title)
                            Text("\(RaceClock.time(run.start)) · \(Int(run.seconds(lab.now))) с · \(Int(run.meters(lab.gps))) м")
                            if run.crew != .MC { Text("Круги · \(run.laps)") }
                        }
                    }
                }
            }.navigationTitle("ТЕСТ · Расписание").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("Готово") { dismiss() } }
        }
    }
}

private struct CockpitControls: View {
    @Bindable var lab: CockpitLab
    @Binding var script: CockpitScenario
    let reset: (Bool?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var page = 0

    var body: some View {
        NavigationStack {
            VStack {
                Picker("Раздел", selection: $page) {
                    Text("Время").tag(0)
                    Text("Датчики").tag(1)
                    Text("Сценарии").tag(2)
                }.pickerStyle(.segmented).padding(.horizontal)
                Form {
                    switch page {
                    case 1: sources
                    case 2: scenarios
                    default: clock
                    }
                }
            }
            .navigationTitle("ТЕСТ · Панель симуляции").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Готово") { dismiss() }.accessibilityIdentifier("cockpit.done") }
        }
    }

    @ViewBuilder private var clock: some View {
        Section {
            Picker("Соревнование", selection: Binding(get: { lab.index }, set: { lab.choose($0) })) {
                ForEach(lab.rounds.indices, id: \.self) { i in Text(lab.rounds[i].name).tag(i) }
            }
            Picker("Роль", selection: Binding(get: { lab.crew }, set: { lab.select($0) })) {
                ForEach(Crew.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented)
        } footer: {
            if lab.active != nil { Text("Завершите выезд для смены роли и этапа.") }
        }.disabled(lab.active != nil)
        Section("Виртуальное время · \(RaceClock.time(lab.now))") {
            Toggle("Ход времени", isOn: $lab.playing)
            Picker("Ускорение", selection: $lab.rate) {
                ForEach([1, 5, 10, 30, 60], id: \.self) { Text("×\($0)").tag($0) }
            }.pickerStyle(.segmented)
            DatePicker("Момент", selection: Binding(get: { lab.now }, set: { lab.seek($0) }),
                       in: lab.stage.startDate...max(lab.stage.endDate, lab.stage.startDate.addingTimeInterval(86400)))
                .disabled(lab.active != nil || lab.playing)
            Button("+ 30 секунд") { lab.advance(30) }
        }
        Section("К началу сессии") {
            ForEach(lab.schedule.filter { $0.status == "scheduled" }) { event in
                Button("\(RaceClock.time(event.plannedStart)) · \(event.title)") {
                    lab.seek(event.plannedStart)
                    dismiss()
                }.disabled(lab.active != nil && event.plannedStart < lab.now)
            }
        }
    }

    @ViewBuilder private var sources: some View {
        Section("Синтетическое движение") {
            Slider(value: Binding(get: { lab.gps.speed }, set: { lab.speed($0) }), in: 0...300, step: 1)
            HStack {
                Button("Стоп") { lab.speed(0) }
                Spacer()
                Button("Движение") { lab.speed(90) }
                Spacer()
                Button("+ 30 с") { lab.advance(30) }
            }.buttonStyle(.borderless)
            Picker("Источник", selection: Binding(get: { lab.gps.source }, set: { lab.signal($0) })) {
                ForEach(SyntheticGPS.Source.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            HStack {
                Button("Скачок координат") { lab.anomaly(jump: true) }
                Button("Низкая точность") { lab.anomaly(jump: false) }
            }.buttonStyle(.borderless).disabled(lab.active == nil)
            Text("\(lab.gps.status) · \(Int(lab.gps.meters)) м")
            if lab.crew != .MC {
                Button("Имитировать круг") { lab.lap(1) }.disabled(lab.active == nil)
            }
        }
        Section("Тестовый канал RATS · в очереди \(lab.pending.count)") {
            Toggle("Связь", isOn: Binding(get: { lab.connected }, set: { lab.link($0, hold: lab.delayed) }))
            Toggle("Задержать изменения", isOn: Binding(get: { lab.delayed }, set: { lab.link(lab.connected, hold: $0) }))
            ForEach(TestSeries.Change.allCases, id: \.self) { edit in
                Button(edit.rawValue) { lab.request(edit) }
                    .disabled(lab.index != 1 || lab.pending.contains(edit) || lab.applied.contains(edit))
            }
            if !lab.message.isEmpty { Text(lab.message).font(.caption) }
        }
    }

    @ViewBuilder private var scenarios: some View {
        Section("Новый тест · прежние выезды будут очищены") {
            Picker("Сценарий", selection: $script) {
                ForEach(CockpitScenario.allCases, id: \.self) { item in
                    Text("\(item.rawValue) · \(item.title)").tag(item)
                }
            }.accessibilityIdentifier("cockpit.script")
            Button("Начать пошагово") { reset(false) }.accessibilityIdentifier("cockpit.step")
            Button("Выполнить сразу") { reset(true) }
            Button("Сбросить тест", role: .destructive) { reset(nil) }
        }
        Section {
            Text("Скорость и путь синтетические. Маршрут не строится по схеме. Канал RATS работает только в памяти. Время и показания не подтверждают команду Race Control.")
        }
    }
}
