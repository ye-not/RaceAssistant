import SwiftUI
import SwiftData
import UserNotifications

struct PlanEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Query(sort: \Stage.startDate) private var stages: [Stage]
    let existing: PersonalPlan?
    let onSave: (Date) -> Void
    @State private var title: String
    @State private var start: Date
    @State private var end: Date
    @State private var timed: Bool
    @State private var place: String
    @State private var note: String
    @State private var stage: Stage?
    @State private var remind: Bool
    @State private var deleting = false
    @State private var saving = false
    @State private var message = ""
    @State private var saved = false

    init(existing: PersonalPlan?, day: Date, initialStage: Stage? = nil, onSave: @escaping (Date) -> Void) {
        self.existing = existing
        self.onSave = onSave
        let date = existing?.start ?? RaceZone.calendar(initialStage).date(bySettingHour: 10, minute: 0, second: 0, of: day) ?? day
        _start = State(initialValue: date)
        _title = State(initialValue: existing?.title ?? "")
        _end = State(initialValue: existing?.end ?? date.addingTimeInterval(3600))
        _timed = State(initialValue: existing?.end != nil)
        _place = State(initialValue: existing?.place ?? "")
        _note = State(initialValue: existing?.note ?? "")
        _stage = State(initialValue: existing?.stage ?? initialStage)
        _remind = State(initialValue: existing?.remind ?? false)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Личный план") {
                    TextField("Название", text: $title).accessibilityIdentifier("plan.title")
                    DatePicker("Начало", selection: $start)
                    Toggle("Указать окончание", isOn: $timed)
                    if timed {
                        DatePicker("Окончание", selection: $end)
                        if end <= start { Text("Выберите время позже начала.").foregroundStyle(.secondary) }
                    }
                    TextField("Место", text: $place)
                    TextField("Заметка", text: $note, axis: .vertical).lineLimit(2...6)
                }
                Section {
                    Picker("Этап", selection: $stage) {
                        Text("Без привязки").tag(nil as Stage?)
                        ForEach(stages) { item in
                            Text((item.season?.championship?.name ?? "") + " · " + item.name + " · " +
                                 item.startDate.formatted(date: .numeric, time: .omitted)).tag(Optional(item))
                        }
                    }.pickerStyle(.navigationLink)
                    Toggle("Напомнить в начале", isOn: $remind)
                    if remind && start <= .now { Text("Для напоминания выберите будущее время.") }
                } footer: {
                    Text("Привязка не меняет расписание, участие и уведомления этапа.")
                }
                if existing != nil {
                    Button("Удалить событие", role: .destructive) { deleting = true }
                }
            }
            .environment(\.timeZone, RaceZone.zone(stage))
            .navigationTitle(existing == nil ? "Новое событие" : "Личное событие")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Отмена") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Сохранить") { Task { await persist(delete: false) } }
                        .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || (timed && end <= start))
                }
            }
            .disabled(saving)
            .interactiveDismissDisabled(saving)
            .confirmationDialog("Удалить личное событие?", isPresented: $deleting) {
                Button("Удалить", role: .destructive) { Task { await persist(delete: true) } }
            }
            .alert("Личный план", isPresented: Binding(get: { !message.isEmpty }, set: { if !$0 { message = "" } })) {
                Button("OK") { if saved { dismiss() } }
            } message: { Text(message) }
        }
    }

    private func persist(delete: Bool) async {
        guard !saving else { return }
        saving = true
        defer { saving = false }
        do {
            // Save only the edited record in a short-lived context. Cancel never mutates the graph.
            try context.save()
            let writer = ModelContext(context.container)
            writer.autosaveEnabled = false
            let item: PersonalPlan
            if let existing {
                guard let current = writer.model(for: existing.persistentModelID) as? PersonalPlan else { throw BackupError.missing }
                item = current
            } else {
                item = PersonalPlan()
                writer.insert(item)
            }
            let key = item.reminderID
            let wasEnabled = item.remind
            if delete {
                writer.delete(item)
            } else {
                item.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
                item.start = start
                item.end = timed ? end : nil
                item.place = place
                item.note = note
                item.remind = remind
                if let stage {
                    guard let linked = writer.model(for: stage.persistentModelID) as? Stage else { throw BackupError.missing }
                    item.stage = linked
                } else { item.stage = nil }
                guard item.valid else { throw BackupError.damaged }
            }
            try writer.save()
            saved = true
            if delete {
                if wasEnabled { UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [key]) }
            } else {
                onSave(start)
                if wasEnabled || item.remind, !(await NotificationManager.shared.updatePlan(item)) {
                    message = "Событие сохранено. Напоминание не установлено. Проверьте разрешения iOS."
                    return
                }
            }
            dismiss()
        } catch { message = "Изменения не сохранены. Повторите попытку." }
    }
}
