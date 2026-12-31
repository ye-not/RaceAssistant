import SwiftUI
import SwiftData

struct EditSafetyCarPeriodView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    let stage: Stage
    let period: SafetyCarPeriod?
    @State private var selectedEvent: ScheduleEvent?
    @State private var lapCount: Int
    @State private var notes: String
    @State private var startedAt: Date
    @State private var endedAt: Date
    @State private var hasEnd: Bool
    @State private var corrected: Double?
    @State private var confirmRemoval = false
    @State private var updateDistance = false
    @State private var errorMessage: String?

    private var raceEvents: [ScheduleEvent] {
        stage.scheduleEvents.filter { $0.isRace }.sorted { $0.plannedStart < $1.plannedStart }
    }

    init(stage: Stage, period: SafetyCarPeriod? = nil, selectedEvent: ScheduleEvent? = nil) {
        self.stage = stage
        self.period = period
        let events = stage.scheduleEvents.filter { $0.isRace }.sorted { $0.plannedStart < $1.plannedStart }
        let event = period?.scheduleEvent ?? selectedEvent ?? SchedulePresentation.current(events, now: .now)
        _selectedEvent = State(initialValue: event)
        _lapCount = State(initialValue: period?.lapCount ?? 0)
        _notes = State(initialValue: period?.notes ?? "")
        let start = period?.startedAt ?? Self.defaultStart(event)
        _startedAt = State(initialValue: start)
        _endedAt = State(initialValue: period?.endedAt ?? start)
        _hasEnd = State(initialValue: period?.endedAt != nil)
        _corrected = State(initialValue: period?.correctedMeters)
    }

    private static func defaultStart(_ event: ScheduleEvent?) -> Date {
        guard let event else { return .now }
        let start = event.actualStart ?? event.plannedStart
        let end = start.addingTimeInterval(TimeInterval(event.actualDuration ?? event.plannedDuration) * 60)
        return event.status == "finished" || end <= .now ? start : .now
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Гонка") {
                    Picker("Гонка", selection: $selectedEvent) {
                        Text("Выберите гонку").tag(nil as ScheduleEvent?)
                        ForEach(raceEvents) { event in
                            Text(SchedulePresentation.raceLabel(event)).tag(event as ScheduleEvent?)
                        }
                    }
                    .onChange(of: selectedEvent?.persistentModelID) { _, _ in
                        // Selecting a past race pre-fills its start, but it remains editable.
                        startedAt = Self.defaultStart(selectedEvent)
                    }
                }
                Section("Конфигурация для статистики") {
                    if let period {
                        Text(period.configurationNameSnapshot ?? "Ранее не указана")
                        Text(period.circuitLengthMetersSnapshot.map { "\($0.formatted()) м" } ?? "Длина не сохранена")
                            .foregroundStyle(.secondary)
                        Toggle("Использовать текущую конфигурацию гонки", isOn: $updateDistance)
                    }
                    if let selectedEvent {
                        Text("Сейчас: \(selectedEvent.effectiveConfiguration?.name ?? "Без конфигурации")")
                        Text(selectedEvent.circuitLengthMeters.map { "\($0.formatted()) м" } ?? "Длина не указана")
                            .foregroundStyle(.secondary)
                    }
                }
                Section("Круги") {
                    Stepper("Кругов под SC: \(lapCount)", value: $lapCount, in: 0...999)
                }
                Section("Начало SC") {
                    DatePicker("Начало", selection: $startedAt, displayedComponents: [.date, .hourAndMinute])
                }
                if period?.isActive != true {
                    Section("Фактические данные") {
                        Toggle("Известно время окончания", isOn: $hasEnd)
                        if hasEnd {
                            DatePicker("Окончание", selection: $endedAt, in: startedAt..., displayedComponents: [.date, .hourAndMinute])
                        }
                        TextField("Пробег вручную, м", value: $corrected, format: .number)
                            .keyboardType(.decimalPad)
                        Text("Оставьте поле пустым для расчёта по GPS. Учёт по кругам ведётся отдельно.").font(.caption)
                    }
                    if let period, let id = period.localTrackID {
                        Section("Локальный трек") {
                            if let track = try? TrackVault.local.read(id) {
                                Text("Точек: \(track.points.count) · \(Int(track.meters.rounded())) м")
                                Text("Участков: \(track.points.filter(\.segmentStart).count)")
                            } else { Text("На этом iPhone файл недоступен") }
                            Button("Удалить GPS-трек", role: .destructive) { confirmRemoval = true }
                                .confirmationDialog("Удалить трек без возможности восстановления? Выезд и круги останутся.", isPresented: $confirmRemoval, titleVisibility: .visible) {
                                    Button("Удалить трек", role: .destructive) { erase(id, from: period) }
                                }
                        }
                    }
                }
                Section("Причина / заметки") {
                    TextEditor(text: $notes).frame(minHeight: 100)
                }
            }
            .navigationTitle(period == nil ? "Добавить выезд SC" : "Редактирование SC")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Сохранить") { save() }.disabled(selectedEvent == nil || (hasEnd && endedAt < startedAt) || (corrected ?? 0) < 0)
                }
            }
            .alert("Не удалось сохранить", isPresented: Binding(
                get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }
            )) {
                Button("OK") { errorMessage = nil }
            } message: { Text(errorMessage ?? "") }
        }
    }

    private func erase(_ id: UUID, from period: SafetyCarPeriod) {
        guard !period.isActive, period.localTrackID == id else { return }
        do {
            RemovalJournal.enqueue([id], in: modelContext)
            period.localTrackID = nil
            try modelContext.save()
            if !RemovalJournal.retry(modelContext) { errorMessage = RemovalJournal.pendingMessage }
        } catch { modelContext.rollback(); errorMessage = error.localizedDescription }
    }

    private func save() {
        guard let selectedEvent, !hasEnd || endedAt >= startedAt,
              corrected.map({ $0.isFinite && $0 >= 0 }) ?? true else {
            errorMessage = String(localized: "Проверьте время и пробег.")
            return
        }
        let target = period ?? SafetyCarPeriod()
        if period == nil { modelContext.insert(target) }
        if period == nil || target.scheduleEvent !== selectedEvent || updateDistance {
            target.captureConfiguration(from: selectedEvent)
        }
        target.scheduleEvent = selectedEvent
        target.lapCount = lapCount
        target.notes = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        target.startedAt = startedAt
        // Manual entry is a completed record, never a live deployment.
        if period == nil || !target.isActive {
            target.isRunning = false
            target.endedAt = hasEnd ? endedAt : nil
            target.correctedMeters = corrected
        }
        do { try modelContext.save(); dismiss() }
        catch { modelContext.rollback(); errorMessage = error.localizedDescription }
    }
}
