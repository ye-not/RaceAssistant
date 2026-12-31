import Foundation
import SwiftData
import Testing
@testable import Race_Assistant

@Suite(.serialized) @MainActor
struct IntegrationTests {
    private func memory() throws -> ModelContainer {
        try ModelContainer(for: AppModelContainer.schema, configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
    }

    @Test func configuration() {
        let local = "http://127.0.0.1:18521"
        let test = "https://example.org/api"
        #expect(ContentAPI.resolve(mode: "off", testBase: test, local: nil) == nil)
        #expect(ContentAPI.resolve(mode: nil, testBase: test, local: nil) == nil)
        let host = "api.example.org"
        #expect(ContentAPI.resolve(mode: "production", testBase: test, local: nil) == nil)
        #expect(ContentAPI.resolve(mode: "production", testBase: test, local: nil, host: host)?.absoluteString == "https://" + host)
        #expect(ContentAPI.resolve(mode: "off", testBase: nil, local: nil, host: host) == nil)
        for invalid in ["api.example.org:80", "api.example.org/path", "api.user@example.org", "localhost", "api.example.org?x"] {
            #expect(ContentAPI.resolve(mode: "production", testBase: nil, local: nil, host: invalid) == nil)
        }
        #expect(ContentAPI.resolve(mode: "testing", testBase: "http://example.org", local: nil) == nil)
        #expect(ContentAPI.resolve(mode: "testing", testBase: "https://" + host, local: nil, host: host) == nil)
        #expect(ContentAPI.resolve(mode: nil, testBase: nil, local: "http://example.org") == nil)
        #if DEBUG && targetEnvironment(simulator)
        #expect(ContentAPI.resolve(mode: nil, testBase: nil, local: local)?.absoluteString == local)
        #expect(ContentAPI.resolve(mode: "testing", testBase: test, local: nil)?.absoluteString == test)
        #else
        #expect(ContentAPI.resolve(mode: "testing", testBase: test, local: local) == nil)
        #endif
    }

    // Only on a disposable simulator. A prior public receipt is supplied outside Git.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["RA_LIVE_RECEIPT"] != nil))
    func publicReadOnly() async throws {
        let env = ProcessInfo.processInfo.environment
        let bytes = try #require(Data(base64Encoded: env["RA_LIVE_RECEIPT"] ?? ""))
        let old = try JSONDecoder().decode(OfficialSchedule.self, from: bytes)
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        setenv("RA_TEST_PRODUCTION", "1", 1)
        defer { unsetenv("RA_TEST_PRODUCTION"); defaults.removePersistentDomain(forName: suite) }
        let base = try #require(ContentAPI.endpoint(""))
        try #require(base.host == Bundle.main.object(forInfoDictionaryKey: "RAProductionHost") as? String && base.scheme == "https")
        let db = try memory()
        let context = db.mainContext
        let sync = ScheduleSync(defaults: defaults)
        // Each iteration represents a separate user action. The app does not retry in a loop.
        for attempt in 1...4 {
            let start = Date()
            await sync.discover(context, base: base, manual: false)
            print("RA024 GET", attempt, start.ISO8601Format(), sync.discoveryMessage ?? "missing result")
            if sync.discoveryMessage != ScheduleSync.message(URLError(.secureConnectionFailed)) { break }
            #expect(try context.fetchCount(FetchDescriptor<Stage>()) == 0)
        }
        try #require(sync.discoveryMessage == String(localized: "Проверка расписаний завершена"))
        #expect(try context.fetchCount(FetchDescriptor<Stage>()) == 0)
        let date = Date(timeIntervalSince1970: 1_960_000_000)
        let role = Role(name: "Local")
        let stage = Stage(name: "Local", startDate: date, endDate: date, myRole: role)
        stage.personalNote = "Keep"
        stage.personalLinks = "https://example.org/"
        context.insert(stage)
        try context.save()
        try old.apply(to: stage, context: context, keepDates: true)
        let event = try #require(stage.scheduleEvents.first)
        event.actualStart = date
        try context.save()
        await sync.discover(context, base: base)
        #expect(stage.publicationState == .withdrawn && stage.publicationWarning != nil)
        let snapshot = stage.officialSnapshot
        await sync.refresh(stage, context: context, manual: true, base: base)
        #expect(stage.publicationState == .withdrawn && stage.officialSnapshot == snapshot)
        #expect(sync.status[stage.persistentModelID] == ScheduleSync.message(OfficialSchedule.Failure.withdrawn))
        #expect(stage.startDate == date && stage.personalNote == "Keep" && stage.myRole === role)
        #expect(stage.personalLinks == "https://example.org/" && event.actualStart == date)
        #expect(stage.scheduleEvents.count == 1 && stage.scheduleEvents.first === event)
        #expect(try context.fetchCount(FetchDescriptor<Stage>()) == 1)
        let links = OfficialContent(defaults: defaults)
        let inbox = UpdateInbox(defaults: defaults)
        await links.refresh()
        await inbox.refresh()
        #expect(!links.refreshFailed && defaults.data(forKey: OfficialContent.key) != nil)
        #expect(!inbox.refreshFailed && defaults.data(forKey: "updates.v1") != nil)
        unsetenv("RA_TEST_PRODUCTION")
        #expect(ContentAPI.endpoint("") == nil)
        #expect(try context.fetchCount(FetchDescriptor<Stage>()) == 1 && stage.officialSnapshot == snapshot)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["RA_FAULT_TEST"] == "1"))
    func faultsAndRecovery() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { unsetenv("RA_LOCAL_CONTENT"); defaults.removePersistentDomain(forName: suite) }
        let links = OfficialContent(defaults: defaults)
        let db = try memory()
        let context = db.mainContext
        let base = URL(string: "http://127.0.0.1:18521")!
        let sync = ScheduleSync(defaults: defaults)
        let raw = try #require(Data(base64Encoded: ProcessInfo.processInfo.environment["RA_DISCOVERY_FIRST"] ?? ""))
        let old = try JSONDecoder().decode(OfficialSchedule.self, from: raw)
        let stage = Stage(name: "Local", startDate: .now, endDate: .now)
        stage.personalNote = "Keep"
        context.insert(stage)
        try context.save()
        try old.apply(to: stage, context: context)
        let snapshot = stage.officialSnapshot
        let event = try #require(stage.scheduleEvents.first)
        let actual = event.plannedStart
        event.actualStart = actual
        try context.save()
        var savedLinks: Data?, savedUpdates: Data?
        for mode in ["ok", "cut", "invalid", "down", "offline", "ok"] {
            let url = mode == "offline" ? "http://127.0.0.1:18522" : "http://127.0.0.1:18523/" + mode
            setenv("RA_LOCAL_CONTENT", url, 1)
            let inbox = UpdateInbox(defaults: defaults)
            await links.refresh()
            await inbox.refresh()
            if mode == "ok" {
                #expect(!links.refreshFailed && !inbox.refreshFailed)
                #expect(links.pair("stage:demo").timing == "https://example.org/timing")
                #expect(inbox.items(UpdateReader(), at: .now, banners: false).first?.id == "local")
                savedLinks = defaults.data(forKey: OfficialContent.key)
                savedUpdates = defaults.data(forKey: "updates.v1")
            } else {
                #expect(links.refreshFailed && inbox.refreshFailed)
                #expect(savedLinks != nil && savedLinks == defaults.data(forKey: OfficialContent.key))
                #expect(savedUpdates != nil && savedUpdates == defaults.data(forKey: "updates.v1"))
                await sync.discover(context, base: URL(string: url)!)
                #expect(sync.discoveryMessage != nil && sync.discoveryMessage != String(localized: "Проверка расписаний завершена"))
                #expect(stage.officialSnapshot == snapshot && event.actualStart == actual)
                stage.personalNote = mode
                try context.save()
            }
        }
        await sync.discover(context, base: base)
        #expect(stage.personalNote == "offline" && stage.officialSnapshot != snapshot && event.actualStart == actual)
        #expect(stage.scheduleEvents.count == 1 && stage.scheduleEvents.first === event)
        let unknown = OfficialSchedule(schemaVersion: 2, version: 1, id: old.id, versionId: UUID(),
                                       series: old.series, stage: old.stage, day: old.day, zone: old.zone, rows: old.rows)
        do {
            _ = try await OfficialSchedule.fetch(from: base, id: old.id, previous: unknown)
            Issue.record("Expected HTTP 409")
        } catch OfficialSchedule.Failure.conflict {}
    }
}
