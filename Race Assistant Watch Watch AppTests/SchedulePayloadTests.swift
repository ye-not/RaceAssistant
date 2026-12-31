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

    @Test func testingMetadataRoundTrip() throws {
        var schedule = try JSONDecoder().decode(WatchScheduleData.self, from: legacy)
        #expect(schedule.testing == nil && schedule.preliminary == nil)
        schedule.testing = true
        schedule.preliminary = true
        let result = try JSONDecoder().decode(WatchScheduleData.self, from: JSONEncoder().encode(schedule))
        #expect(result.testing == true && result.preliminary == true)
        #expect(result.events.count == schedule.events.count)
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

        // Reconnect after several missed revisions. Replay and delayed clears
        // must leave the same offline snapshot, even after reopening defaults.
        let source = UUID()
        func transmit(_ bytes: Data, _ sequence: Int) async throws {
            let version = WatchRevision(source: source, sequence: sequence)
            manager.session(WCSession.default, didReceiveMessage: [
                "schedule": bytes, "revision": try JSONEncoder().encode(version),
                "sentAt": Double(sequence)
            ])
            await Task { @MainActor in
                #expect(manager.scheduleData?.stageName == "Replacement")
                #expect(WatchInbox.load(.standard)?.revision?.sequence == 9)
            }.value
        }
        try await transmit(replacement, 9)
        try await transmit(replacement, 9)
        try await transmit(clear, 6)
        try await transmit(Data("{".utf8), 10)
        let saved = try #require(WatchInbox.load(.standard))
        let offline = try JSONDecoder().decode(WatchScheduleData.self, from: saved.bytes)
        #expect(offline.stageName == "Replacement")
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

extension SchedulePayloadTests {
    @Test func restoredInboxRejectsReorderedPacketsAndAcceptsOfflineCatchUp() throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let source = UUID()
        let bytes = try payload("Saved")
        let clear = try payload("", available: false)
        func packet(_ value: Int, _ data: Data, _ stamp: Double) -> WatchInbox {
            WatchInbox(bytes: data, sentAt: stamp, revision: WatchRevision(source: source, sequence: value))
        }
        let first = packet(7, bytes, 2)
        try first.save(defaults)
        let reopened = try #require(UserDefaults(suiteName: name))
        let cached = try #require(WatchInbox.load(reopened))
        #expect(cached.bytes == bytes)
        #expect(first.canReplace(cached))
        #expect(!packet(7, clear, 2).canReplace(cached))
        #expect(!packet(6, clear, 3).canReplace(cached))
        #expect(!WatchInbox(bytes: clear, sentAt: 4, revision: nil).canReplace(cached))
        let other = WatchRevision(source: UUID(), sequence: 20)
        #expect(!WatchInbox(bytes: clear, sentAt: 5, revision: other).canReplace(cached))
        let latest = packet(10, try payload("Connected"), 1)
        #expect(latest.canReplace(cached))
        try latest.save(reopened)
        #expect(WatchInbox.load(defaults)?.bytes == latest.bytes)
        #expect(!first.canReplace(WatchInbox.load(defaults)))
    }

    @Test func repeatDoesNotMultiplyFutureReminderKeys() throws {
        let schedule = try JSONDecoder().decode(WatchScheduleData.self, from: legacy)
        let now = Date(timeIntervalSinceReferenceDate: 0)
        let event = WatchScheduleItem(id: UUID(), title: "Work", start: now.addingTimeInterval(300),
                                      duration: 10, classes: [], roles: ["SC"], isRace: false,
                                      remind10Minutes: true, remind5Minutes: true, remind1Minute: true)
        let packet = WatchScheduleData(championshipName: schedule.championshipName, seasonYear: 2027,
                                       stageName: "Trial", circuitName: "", myRole: "SC", events: [event])
        let keys = packet.reminders(after: now)
        #expect(keys.count == 1)
        #expect(keys.first?.minutes == 1)
        #expect(keys.union(packet.reminders(after: now)) == keys)
    }
}

extension SchedulePayloadTests {
    @Test func manualTapImmediatelyAfterActivationAndRepeatedRequests() throws {
        var refresh = WatchRefresh()
        let now = Date()
        let automaticRequest = refresh.begin(manual: false, reachable: true, now: now)
        let automatic = try #require(automaticRequest)
        let duplicate = refresh.begin(manual: false, reachable: true, now: now)
        #expect(duplicate == nil)
        let firstRequest = refresh.begin(manual: true, reachable: true, now: now)
        let first = try #require(firstRequest)
        let retryRequest = refresh.begin(manual: true, reachable: true, now: now)
        let retry = try #require(retryRequest)
        refresh.finish(automatic, message: "old error")
        refresh.finish(first, message: "old timeout")
        #expect(refresh.pending == retry)
        refresh.received(available: true)
        refresh.finish(retry, message: "late timeout")
        #expect(refresh.message == "Расписание получено")
        #expect(refresh.pending == nil)
    }

    @Test func reconnectWithinThrottlePeriodRetriesImmediately() throws {
        var refresh = WatchRefresh()
        let now = Date()
        let previousRequest = refresh.begin(manual: true, reachable: true, now: now)
        let previous = try #require(previousRequest)
        let offline = refresh.begin(manual: true, reachable: false, now: now)
        #expect(offline == nil)
        #expect(refresh.message == "Нет связи с iPhone")
        let currentRequest = refresh.begin(manual: false, reachable: true, now: now)
        let current = try #require(currentRequest)
        refresh.finish(previous, message: "late failure")
        #expect(refresh.pending == current)
        refresh.received(available: false)
        #expect(refresh.pending == nil)
        #expect(refresh.message == "Нет выбранного этапа с расписанием")
    }
}

extension SchedulePayloadTests {
    @Test func manualTapWhileLockedIsRetriedOnce() {
        var refresh = WatchRefresh()
        let locked = refresh.begin(manual: true, reachable: false, now: .now, needsUnlock: true)
        #expect(locked == nil && refresh.retryManual)
        #expect(refresh.message == String(localized: "Разблокируйте iPhone после перезапуска"))
        let retry = refresh.begin(manual: refresh.retryManual, reachable: true, now: .now)
        #expect(retry != nil && !refresh.retryManual)
        refresh.received(available: true)
        let duplicate = refresh.begin(manual: false, reachable: true, now: .now)
        #expect(duplicate == nil)
    }
}

extension SchedulePayloadTests {
    @Test func publicationWarningAndReminders() throws {
        var schedule = try JSONDecoder().decode(WatchScheduleData.self, from: legacy)
        var event = try #require(schedule.events.first)
        event.official = true
        for state in ["withdrawn", "cancelled", "suspended"] {
            schedule.publicationState = state
            let restored = try JSONDecoder().decode(WatchScheduleData.self, from: JSONEncoder().encode(schedule))
            #expect(restored.publicationWarning != nil && !restored.allowsReminder(event))
            #expect(restored.allowsReminder(schedule.events[0]))
        }
        schedule.publicationState = "active"
        #expect(schedule.allowsReminder(event) && schedule.publicationWarning == nil)
    }
}
