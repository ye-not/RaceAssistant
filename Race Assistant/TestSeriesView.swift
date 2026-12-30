import SwiftUI
import SwiftData
import UserNotifications

struct TestSeriesView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var run: TestSeries?
    @State private var busy = false
    @State private var message = ""
    @State private var warning = ""

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Image("Series_RATS").resizable().scaledToFit().frame(maxWidth: 250)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .frame(maxWidth: .infinity).accessibilityLabel("Race Assistant Test Series")
                    Text("На время теста Watch и CarPlay показывают RATS. Этапы не попадут в общий календарь. Завершение и перезапуск удалят тестовые данные и напоминания.")
                        .font(.subheadline)
                    Button(run == nil ? "Запустить гоночный день" : "Запустить заново") { launch() }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("rats.start")
                } footer: {
                    Text("Старт через 1, 5, 10 и 15 минут. По умолчанию включены напоминания за минуту. Роль и уведомления можно изменить в расписании.")
                }
                if !warning.isEmpty { Text(warning).foregroundStyle(.orange) }
                if let run {
                    Section("Moscow Raceway · GP9") {
                        NavigationLink {
                            StageDetailView(stage: run.stage, isTestDay: true)
                                .modelContainer(run.container)
                        } label: {
                            Label("Расписание и участие", systemImage: "calendar.badge.clock")
                        }
                        .accessibilityIdentifier("rats.schedule")
                        Text("Ночная тренировка · 23:55–00:10 по местному времени").font(.caption)
                    }
                    Section("Обновления расписания") {
                        ForEach(TestSeries.Change.allCases, id: \.self) { change in
                            Button {
                                update(run, change)
                            } label: {
                                HStack {
                                    Text(change.rawValue)
                                    if run.changes.contains(change) { Image(systemName: "checkmark") }
                                }
                            }
                            .disabled(run.changes.contains(change))
                        }
                        if !message.isEmpty { Text(message).font(.subheadline) }
                    }
                    Section("Календарь RATS") {
                        ForEach(run.stages) { stage in
                            VStack(alignment: .leading) {
                                Text(stage.name).font(.headline)
                                Text("\(stage.startDate.formatted(date: .abbreviated, time: .omitted)) · \(stage.circuit?.name ?? "")")
                            }
                        }
                    }
                }
            }
            .id(run.map(ObjectIdentifier.init))
            .overlay { if busy { ProgressView().padding().background(.regularMaterial, in: Capsule()) } }
            .navigationTitle("RATS · Тест")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(run == nil ? "Закрыть" : "Завершить") {
                        busy = true
                        Task {
                            await run?.stop()
                            AppStores.current.demo = nil
                            PhoneWatchConnectivityManager.shared.sendPreferredStage()
                            dismiss()
                        }
                    }
                }
            }
            .disabled(busy)
        }
        .interactiveDismissDisabled(busy || run != nil)
    }

    private func launch() {
        busy = true
        Task {
            defer { busy = false }
            do {
                await NotificationManager.shared.requestPermission()
                let next = try TestSeries(now: .now)
                await run?.stop()
                AppStores.current.demo = nil
                TestSeries.clearOrphanedAlerts()
                guard !DeploymentGPS.shared.recording else {
                    warning = String(localized: "Сначала остановите запись GPS рабочего выезда.")
                    return
                }
                DeploymentGPS.shared.stop()
                AppStores.current.demo = next.container
                run = next
                message = ""
                await refresh(next)
            } catch {
                warning = "Не удалось создать тестовый день. Повторите запуск."
            }
        }
    }

    private func update(_ day: TestSeries, _ change: TestSeries.Change) {
        busy = true
        Task {
            defer { busy = false }
            do {
                let lines = try day.update(change)
                message = lines.isEmpty ? "Обновлено. Для выбранного участия изменений нет." : lines.joined(separator: "\n")
                await refresh(day)
            } catch {
                warning = "Обновление не применено. Перезапустите тестовый день."
            }
        }
    }

    private func refresh(_ day: TestSeries) async {
        let scheduled = await NotificationManager.shared.restoreFallback(for: day.stage)
        PhoneWatchConnectivityManager.shared.sendPreferredStage()
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        warning = settings.authorizationStatus == .denied ? "Уведомления отключены в настройках iPhone." :
            (scheduled ? "" : "Не все напоминания удалось запланировать.")
    }
}
