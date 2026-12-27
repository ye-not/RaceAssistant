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
    private static let upcomingFixture: ModelContainer? = {
        guard let input = ProcessInfo.processInfo.environment["RA_UI_FUTURE_STAGES"],
              let count = Int(input), (0...12).contains(count) else { return nil }
        do {
            let config = ModelConfiguration(isStoredInMemoryOnly: true)
            let store = try ModelContainer(for: PersonalPlan.self, Championship.self, Stage.self, Circuit.self,
                                           Role.self, RaceInterruption.self, configurations: config)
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
            // Today belongs in the full list but must not affect the hidden count.
            for index in 0...count {
                let date = calendar.date(byAdding: .day, value: index, to: today)!
                store.mainContext.insert(Stage(name: "Fixture-\(index)-end", startDate: date, endDate: date, season: season, circuit: index == 0 ? track : nil))
            }
            try store.mainContext.save()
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
                        guard Self.upcomingFixture == nil else { return }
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
                            }
                        }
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
