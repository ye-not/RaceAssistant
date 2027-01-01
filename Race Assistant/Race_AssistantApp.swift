//
//  Race_AssistantApp.swift
//  Race Assistant
//
//  Created by Petr on 21.08.2026.
//

import SwiftUI
import SwiftData

@main
struct Race_AssistantApp: App {

    #if DEBUG && targetEnvironment(simulator)
    // UI tests exercise the real queries without seeding or editing a persistent store.
    static let upcomingFixture: ModelContainer? = {
        guard let input = ProcessInfo.processInfo.environment["RA_UI_FUTURE_STAGES"],
              let count = Int(input), (0...12).contains(count) else { return nil }
        do {
            let config = ModelConfiguration(isStoredInMemoryOnly: true)
            let store = try ModelContainer(for: AppModelContainer.schema, configurations: [config])
            let explorer = ProcessInfo.processInfo.environment["RA_UI_EXPLORER"]
            if explorer == "empty" { return store }
            let calendar = Calendar.current
            let today = calendar.startOfDay(for: .now)
            let series = Championship(name: "Preview")
            let season = Season(year: calendar.component(.year, from: today), championship: series)
            store.mainContext.insert(series)
            store.mainContext.insert(season)
            let track = Circuit(name: "Fixture Track")
            store.mainContext.insert(track)
            if ProcessInfo.processInfo.environment["RA_UI_TILES"] == "1" {
                store.mainContext.insert(Championship(name: "Series B"))
                for code in ["A", "B", "C", "D", "E"] {
                    store.mainContext.insert(Circuit(name: "Track " + code))
                }
            }
            if ProcessInfo.processInfo.environment["RA_UI_PERSONAL_DAY"] == "1" {
                series.isFollowed = true
                let karting = Championship(name: "FIA Karting")
                let second = Season(year: season.year, championship: karting)
                let end = calendar.date(byAdding: .day, value: 1, to: today)!
                let race = Stage(name: "Кубок · Финал", startDate: today, endDate: end, season: second)
                race.participation = .athlete
                store.mainContext.insert(karting)
                store.mainContext.insert(second)
                store.mainContext.insert(race)
                store.mainContext.insert(Stage(name: "Кубок · Этап 2", startDate: end, endDate: end, season: second))
            }
            if ProcessInfo.processInfo.environment["RA_UI_SERIES_ROWS"] == "1" {
                series.name = "Кубок · Эндуранс"
                track.name = "Крепость Грозная"
                let from = calendar.date(byAdding: .day, value: 2, to: today)!
                let end = calendar.date(byAdding: .day, value: 4, to: today)!
                let title = "Уик-энд 2 · Гонка на выносливость · Спортивные прототипы и автомобили GT"
                store.mainContext.insert(Stage(name: title, startDate: from, endDate: end, season: season, circuit: track))
                store.mainContext.insert(Stage(name: "Уик-энд 3", startDate: end, endDate: end, season: season))
            }
            // Today belongs in the full list, including its count.
            let weekend = ProcessInfo.processInfo.environment["RA_UI_WEEKEND"] == "1"
            for index in 0...count where !weekend {
                let date = calendar.date(byAdding: .day, value: index, to: today)!
                store.mainContext.insert(Stage(name: "Fixture-\(index)-end", startDate: date, endDate: date, season: season, circuit: index == 0 ? track : nil))
            }
            if ProcessInfo.processInfo.environment["RA_UI_TESTING"] == "1" {
                series.name = "Тестовая серия"
                track.name = "Bahrain International Circuit"
                let stage = Stage(name: "Предсезонные тесты", startDate: today, endDate: today, season: season, circuit: track)
                stage.eventKind = .test
                store.mainContext.insert(stage)
            }
            if weekend {
                let context = store.mainContext
                series.name = "Тестовая серия"
                track.name = "Moscow Raceway"
                track.country = "Россия"
                let gp = CircuitConfiguration(name: "GP9 (DTM)", lengthMeters: 3931, circuit: track)
                context.insert(gp)
                if let url = Bundle.main.url(forResource: "MRW_GP9", withExtension: "svg") {
                    gp.schemeData = try Data(contentsOf: url)
                    gp.schemeMIMEType = "image/svg+xml"
                }
                let previous = Season(year: season.year - 1, championship: series)
                context.insert(previous)
                let old = today.addingTimeInterval(-360 * 86400)
                context.insert(Stage(name: "Архивный этап", startDate: old, endDate: old, season: previous))
                let race = Stage(name: "Кубок · Финал", startDate: today, endDate: today.addingTimeInterval(129600), season: season, circuit: track)
                context.insert(race)
                race.circuitConfiguration = gp
                race.participation = .spectator
                for (title, offset) in [("Квалификация", -900.0), ("Гонка GT", 3600), ("Гонка 2", 86400)] {
                    context.insert(ScheduleEvent(title: title, plannedStart: Date.now.addingTimeInterval(offset),
                                                 plannedDuration: 40, stage: race))
                }
                let item = PersonalPlan(title: "Встреча в паддоке", start: Date.now.addingTimeInterval(2100))
                context.insert(item)
                item.stage = race
                race.personalNote = "Взять пропуск"
                if ProcessInfo.processInfo.environment["RA_UI_SYNC"] == "1" {
                    try context.save()
                    let id = UUID(), session = UUID()
                    let day = DateFormatter()
                    day.locale = Locale(identifier: "en_US_POSIX")
                    day.dateFormat = "yyyy-MM-dd"
                    for version in 1...2 {
                        let time = version == 1 ? "09" : "10"
                        let row = OfficialSchedule.Row(id: session, title: "Спринт", start: time + ":00:00",
                            end: time + ":30:00", next_day: false, minutes: 30, kind: "race")
                        try OfficialSchedule(schemaVersion: 2, version: version, id: id, versionId: UUID(),
                            series: series.name, stage: race.name, day: day.string(from: today),
                            zone: "Europe/Moscow", rows: [row]).apply(to: race, context: context)
                    }
                }
            }
            if explorer == "map" {
                track.city = "Волоколамск"
                track.latitude = 55.994996
                track.longitude = 36.272081
                track.defaultConfiguration = track.configurations.first
                series.name = "СМП РСКГ"
                for point in CircuitPoint.catalog.values {
                    store.mainContext.insert(Circuit(name: point.name, city: point.city, country: point.country))
                }
                store.mainContext.insert(Circuit(name: "Без координат"))
            }
            if explorer == "catalog" {
                series.name = "СМП РСКГ"
                track.shortName = "MRW"
                track.city = "Волоколамск"
                let context = store.mainContext
                for title in ["Formula 1", "REC", "Любительский чемпионат по кольцевым гонкам на автомобилях с открытыми колёсами"] {
                    context.insert(Championship(name: title))
                }
                if ProcessInfo.processInfo.environment["RA_UI_EXPLORER_SCROLL"] == "1" {
                    for i in 1...8 { context.insert(Championship(name: "Кубок · \(i)")) }
                }
                for name in ["Автодром", "Клубная трасса", "Мини-кольцо"] { context.insert(Circuit(name: name)) }
            }
            try store.mainContext.save()
            if explorer == "catalog" { try ContentIndex.bind(store.mainContext) }
            return store
        } catch {
            fatalError("Upcoming stages fixture failed: \(error)")
        }
    }()
    #endif

    @ObservedObject private var stores = AppStores.current

    var sharedModelContainer: ModelContainer? {
        #if DEBUG && targetEnvironment(simulator)
        if let fixture = Self.upcomingFixture { return fixture }
        #endif
        return try? stores.live.get()
    }

    var body: some Scene {
        WindowGroup {
            if let sharedModelContainer {
                ContentView()
                    .task {
                        #if DEBUG && targetEnvironment(simulator)
                        if Self.upcomingFixture != nil {
                            if ProcessInfo.processInfo.environment["RA_UI_SYNC_PAIR"] == "1" {
                                PhoneWatchConnectivityManager.shared.sendPreferredStage()
                            }
                            return
                        }
                        #endif
                        let context = sharedModelContainer.mainContext

                        // A restored snapshot already contains its catalogs, including deliberate deletions.
                        if !stores.usingRestoredStore {
                            if UserDefaults.standard.integer(forKey: "RaceAssistantSeedImportVersion") == 0 {
                                DefaultReferenceData.seedIfNeeded(modelContext: context)
                            }

                            SeedDataImporter.importIfNeeded(
                                modelContext: context
                            )
                            if UserDefaults.standard.integer(forKey: "RaceAssistantSeedImportVersion") >= 5 {
                                ChampionshipClassSetup.configure(context)
                                CircuitConfigurationSetup.seedMRW(context)
                                CircuitCatalogSetup.apply(context)
                                StageClassSetup.configure(context)
                                do { try DakarCalendar.install(context) }
                                catch { print("Календарь Dakar не сохранён") }
                                do { try TestingCalendar.install(context) }
                                catch { print("Календарь тестов не сохранён") }
                            }
                        }
                        RemovalJournal.retry(context)
                        try? ContentIndex.bind(context)
                        await stores.rebuildRemindersIfNeeded(context)
                        _ = await StewardReminderManager.synchronize(context)
                        PhoneWatchConnectivityManager.shared.sendPreferredStage()
                    }
                    .modelContainer(sharedModelContainer)
                    .id(ObjectIdentifier(sharedModelContainer))
            } else {
                RecoveryScreen(stores: stores)
            }
        }
    }
}
