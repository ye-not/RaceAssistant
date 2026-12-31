import Foundation
import SwiftData

@MainActor
enum AppModelContainer {
    static var schema: Schema {
        Schema([
            LocalRemoval.self,
            PersonalPlan.self,
            Championship.self,
            Season.self,
            Stage.self,
            RaceWeekend.self,
            ScheduleEvent.self,
            Circuit.self,
            CircuitConfiguration.self,
            Role.self,
            RaceClass.self,
            EventRole.self,
            EventClass.self,
            SafetyCarPeriod.self,
            RaceInterruption.self,
            StewardIncident.self,
            StewardIncidentTask.self,
        ])
    }

    static var shared: Result<ModelContainer, Error> {
        if let test = AppStores.current.demo { return .success(test) }
        return AppStores.current.live
    }

    static func original() throws -> ModelContainer {
        let schema = AppModelContainer.schema

        let configuration = ModelConfiguration(
            schema: schema,
            isStoredInMemoryOnly: false
        )

        guard let domain = Bundle.main.bundleIdentifier else { throw StoreTransition.Failure.incomplete }
        let transition = StoreTransition(source: configuration.url, defaults: .standard, domain: domain)
        return try transition.open { url in
            let config = ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none)
            return try ModelContainer(for: schema, configurations: [config])
        }
    }
}
