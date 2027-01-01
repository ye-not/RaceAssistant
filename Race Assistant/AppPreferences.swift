import SwiftUI
import AppMetricaCore

enum Metrics {
    enum Event: String, CaseIterable {
        case app_open, screen_view, championship_open, circuit_open, weekend_open, calendar_open
        case search_used, subscription_changed, race_update_open, race_update_dismiss, cockpit_open
    }
    private static var started = false
    static func allowed(consent: Bool, production: Bool, demo: Bool) -> Bool {
        consent && production && !demo
    }
    static var production: Bool {
        #if DEBUG || targetEnvironment(simulator)
        false
        #else
        Bundle.main.appStoreReceiptURL?.lastPathComponent == "receipt" &&
            Bundle.main.path(forResource: "embedded", ofType: "mobileprovision") == nil &&
            ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil
        #endif
    }
    static func configure() {
        let enabled = allowed(consent: UserDefaults.standard.bool(forKey: "metrics.optIn"),
                              production: production, demo: AppStores.current.demo != nil)
        if started { AppMetrica.setDataSendingEnabled(enabled); return }
        guard enabled, let key = Bundle.main.object(forInfoDictionaryKey: "RAMetricaKey") as? String,
              UUID(uuidString: key) != nil, let config = AppMetricaConfiguration(apiKey: key) else { return }
        config.locationTracking = false
        config.sessionsAutoTracking = false
        config.accurateLocationTracking = false
        config.advertisingIdentifierTrackingEnabled = false
        config.appOpenTrackingEnabled = false
        config.revenueAutoTrackingEnabled = false
        config.dataSendingEnabled = true
        AppMetrica.activate(with: config)
        started = true
    }
    static func record(_ event: Event) {
        guard started, allowed(consent: UserDefaults.standard.bool(forKey: "metrics.optIn"),
                               production: production, demo: AppStores.current.demo != nil) else { return }
        AppMetrica.reportEvent(name: event.rawValue, onFailure: nil)
    }
}

enum RaceZone {
    static func resolve(_ mode: String, track: String?, custom: String, device: TimeZone = .autoupdatingCurrent) -> TimeZone {
        let id = mode == "track" ? track : mode == "custom" ? custom : nil
        return id.flatMap(TimeZone.init(identifier:)) ?? device
    }
    static func zone(_ stage: Stage?) -> TimeZone {
        let defaults = UserDefaults.standard
        return resolve(defaults.string(forKey: "clock.mode") ?? "device", track: stage?.scheduleTimeZoneIdentifier,
                       custom: defaults.string(forKey: "clock.zone") ?? "Europe/Moscow")
    }
    static func label(_ date: Date, zone: TimeZone, pattern: String) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ru_RU")
        f.timeZone = zone
        f.dateFormat = pattern
        return f.string(from: date)
    }
    static func calendar(_ stage: Stage?) -> Calendar {
        var result = Calendar.autoupdatingCurrent
        result.timeZone = zone(stage)
        return result
    }
}

struct PreferencesView: View {
    @AppStorage("clock.mode") private var mode = "device"
    @AppStorage("clock.zone") private var zone = "Europe/Moscow"
    @AppStorage("appearance") private var appearance = "system"
    @AppStorage("metrics.optIn") private var analytics = false
    @AppStorage("calendar.month") private var month = true
    let inbox: UpdateInbox
    var backup: () -> Void
    var testSeries: () -> Void
    var cockpit: () -> Void

    var body: some View {
        Form {
            if ServerStatus.visible {
                ServerStatusSection(inbox: inbox)
            }
            Section("Внешний вид") {
                Picker("Тема", selection: $appearance) {
                    Text("Системная").tag("system")
                    Text("Светлая").tag("light")
                    Text("Тёмная").tag("dark")
                }
            }
            Section {
                Picker("Время расписания", selection: $mode) {
                    Text("Устройство").tag("device")
                    Text("Автодром").tag("track")
                    Text("Другой пояс").tag("custom")
                }
                if mode == "custom" {
                    Picker("Часовой пояс", selection: $zone) {
                        ForEach(TimeZone.knownTimeZoneIdentifiers, id: \.self) { Text($0) }
                    }
                }
            } header: { Text("Дата и время") } footer: {
                Text(mode == "track" ? "Если в расписании нет пояса трассы, используется время устройства. Общий календарь — по устройству." : "Расписание · " + RaceZone.zone(nil).identifier + ". Время срабатывания напоминаний не меняется.")
            }
            Section("Мои предпочтения") {
                Picker("Календарь", selection: $month) {
                    Text("Месяц").tag(true)
                    Text("Неделя").tag(false)
                }
            }
            Section("Уведомления") {
                Link("Настройки приложения в iOS", destination: URL(string: UIApplication.openSettingsURLString)!)
            }
            Section("Устройства") {
                NavigationLink("Диагностика") { DiagnosticsView() }
            }
            Section("Данные") {
                Button("Резервная копия", action: backup)
            }
            Section {
                Toggle("Аналитика AppMetrica", isOn: $analytics)
                    .onChange(of: analytics) { _, _ in Metrics.configure() }
            } header: { Text("Конфиденциальность") } footer: {
                Text("Необязательно. События использования, технические сведения об устройстве и идентификатор установки. Без текстов, ссылок, координат и рекламного ID. В тестовых сборках отправка отключена.")
            }
            Section("О приложении") {
                NavigationLink("История изменений · \(ReleaseHistory.currentVersion) (\(ReleaseHistory.currentBuild))") { ReleaseHistoryView() }
            }
            Section("Инструменты разработчика") {
                Button("RATS · Тестовый чемпионат", action: testSeries)
                if RaceCockpitView.available { Button("Race Cockpit · тест", action: cockpit) }
            }
        }.navigationTitle("Настройки")
        .onChange(of: mode) { _, _ in PhoneWatchConnectivityManager.shared.sendPreferredStage() }
        .onChange(of: zone) { _, _ in PhoneWatchConnectivityManager.shared.sendPreferredStage() }
    }
}
