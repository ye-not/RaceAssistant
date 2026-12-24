import Foundation
import Testing
import WatchConnectivity
@testable import Race_Assistant_Watch_Watch_App

@MainActor
struct SchedulePayloadTests {
    private let legacy = Data("""
        {"championshipName":"Series","seasonYear":2026,"stageName":"Legacy",
         "circuitName":"Circuit","myRole":"SC","events":[
          {"id":"00000000-0000-0000-0000-000000000001","title":"Race","start":0,
           "duration":20,"classes":[],"roles":[],"remind10Minutes":false,
           "remind5Minutes":false,"remind1Minute":false}]}
        """.utf8)

    @Test func legacyEventDecodesWithoutNewFields() throws {
        let schedule = try JSONDecoder().decode(WatchScheduleData.self, from: legacy)
        #expect(schedule.stageAvailable == nil)
        #expect(schedule.stewardIncidents == nil)
        let event = try #require(schedule.events.first)
        #expect(event.title == "Race")
        #expect(event.isRace == nil)
        #expect(event.groupTitle == nil)
    }

    @Test func invalidJSONIsNotAClearMessage() throws {
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(WatchScheduleData.self, from: Data("{".utf8))
        }
        let clear = try JSONDecoder().decode(WatchScheduleData.self, from: payload("", available: false))
        #expect(clear.stageAvailable == false)
        #expect(clear.events.isEmpty)
    }

    private func payload(_ name: String, available: Bool = true) throws -> Data {
        try JSONEncoder().encode(WatchScheduleData(
            championshipName: available ? "Series" : "", seasonYear: available ? 2026 : 0,
            stageName: name, circuitName: "", myRole: "", events: [], stageAvailable: available
        ))
    }

    #if targetEnvironment(simulator)
    // The delegate writes standard defaults and starts notification work.
    // Opt in only on a fresh disposable pair with TEST_RUNNER_RA_SPORT_WATCH_SIMULATOR=<Watch UDID>.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["RA_SPORT_WATCH_SIMULATOR"] != nil))
    func receiveOnDisposableWatch() async throws {
        let env = ProcessInfo.processInfo.environment
        let device = try #require(env["SIMULATOR_UDID"])
        try #require(env["RA_SPORT_WATCH_SIMULATOR"] == device)
        let defaults = UserDefaults.standard
        let cache = "raceassistant.watch.schedule.v1"
        let revision = "raceassistant.watch.schedule.revision"
        let manager = WatchConnectivityManager.shared
        try #require(defaults.object(forKey: cache) == nil)
        try #require(defaults.object(forKey: revision) == nil)
        try #require(manager.scheduleData == nil)

        func deliver(_ message: [String: Any], expected: Data, sentAt: Double) async {
            // Queue behind the delegate's main actor hop. Supply no sync token.
            manager.session(WCSession.default, didReceiveMessage: message)
            await Task { @MainActor in
                #expect(defaults.data(forKey: cache) == expected)
                #expect(defaults.object(forKey: revision) as? Double == sentAt)
            }.value
        }

        let first = try payload("First")
        let replacement = try payload("Replacement")
        let clear = try payload("", available: false)
        await deliver(["schedule": legacy], expected: legacy, sentAt: 0)
        await deliver(["schedule": first, "sentAt": 2.0], expected: first, sentAt: 2)
        await deliver(["schedule": clear, "sentAt": 1.0], expected: first, sentAt: 2)
        await deliver(["schedule": replacement, "sentAt": 2.0], expected: replacement, sentAt: 2)
        await deliver(["schedule": replacement, "sentAt": 2.0], expected: replacement, sentAt: 2)
        await deliver(["sentAt": 3.0], expected: replacement, sentAt: 2)
        await deliver(["schedule": Data("{".utf8), "sentAt": 4.0], expected: replacement, sentAt: 2)
        #expect(manager.scheduleData?.stageName == "Replacement")
        await deliver(["schedule": clear, "sentAt": 3.0], expected: clear, sentAt: 3)
        #expect(manager.scheduleData?.stageAvailable == false)
    }
    #endif
}

extension SchedulePayloadTests {
    @Test func generalOfficialRetainsAllRolesAndLegacyFilterStillWorks() throws {
        func packet(_ code: String, _ participation: String?) -> WatchScheduleData {
            WatchScheduleData(championshipName: "Series", seasonYear: 2027, stageName: "Round",
                              circuitName: "", myRole: code, events: [], participationRawValue: participation)
        }
        let general = packet("", "official")
        #expect(general.roleLabel == "Судья / Official")
        for code in ["MC", "SC"] {
            let item = WatchScheduleItem(id: UUID(), title: "Work", start: .now, duration: 10,
                                         classes: [], roles: [code], isRace: false,
                                         remind10Minutes: true, remind5Minutes: false, remind1Minute: false)
            #expect(general.includes(item))
            #expect(packet("MC", nil).includes(item) == (code == "MC"))
            #expect(packet("SC", "official").includes(item) == (code == "SC"))
        }
    }
}
