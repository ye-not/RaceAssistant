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
            let store = try ModelContainer(for: Championship.self, Stage.self, Circuit.self,
                                           Role.self, RaceInterruption.self, configurations: config)
            let calendar = Calendar.current
            let today = calendar.startOfDay(for: .now)
            let series = Championship(name: "Preview")
            let season = Season(year: calendar.component(.year, from: today), championship: series)
            store.mainContext.insert(series)
            store.mainContext.insert(season)
            let track = Circuit(name: "Fixture Track")
            store.mainContext.insert(track)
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

    var sharedModelContainer: ModelContainer? {
        #if DEBUG && targetEnvironment(simulator)
        if let fixture = Self.upcomingFixture { return fixture }
        #endif
        return try? AppModelContainer.shared.get()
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
                        }
                        _ = await StewardReminderManager.synchronize(context)
                        PhoneWatchConnectivityManager.shared.sendPreferredStage()
                    }
                    .modelContainer(sharedModelContainer)
            } else {
                ContentUnavailableView("Не удалось открыть данные", systemImage: "externaldrive.badge.exclamationmark",
                    description: Text("Не удаляйте приложение. Проверьте свободное место и перезапустите приложение."))
            }
        }
    }
}
