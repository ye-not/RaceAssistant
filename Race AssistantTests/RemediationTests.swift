import Foundation
import SwiftData
import Testing
@testable import Race_Assistant

@MainActor
struct RemediationTests {
    private func store(_ url: URL) throws -> ModelContainer {
        let schema = AppModelContainer.schema
        return try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none)])
    }

    private func edition() -> OfficialSchedule {
        let row = OfficialSchedule.Row(id: UUID(), title: "Race", start: "09:00:00", end: "09:15:00",
                                       next_day: false, minutes: 15, kind: "race")
        return OfficialSchedule(schemaVersion: 2, version: 1, id: UUID(), versionId: UUID(),
            series: "Series", stage: "Round", day: "2030-01-03", zone: "UTC", rows: [row])
    }

    @Test func firstDateRequiresProofAndEditorsBlockCommit() async throws {
        let config = ModelConfiguration(isStoredInMemoryOnly: true)
        let db = try ModelContainer(for: AppModelContainer.schema, configurations: [config])
        let context = db.mainContext
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let stage = Stage(name: "Keep", startDate: date, endDate: date)
        context.insert(stage)
        try context.save()
        let next = edition()
        let previous = ["schedule.seed.ids", "schedule.seed.dates"].map { ($0, UserDefaults.standard.object(forKey: $0)) }
        defer { for (key, value) in previous { UserDefaults.standard.set(value, forKey: key) } }
        #expect(!ScheduleSync.safeDates(stage, next))
        ScheduleIndex.rememberSeed([stage], defaults: .standard)
        #expect(ScheduleSync.safeDates(stage, next))
        stage.startDate = date.addingTimeInterval(86400)
        stage.endDate = stage.startDate
        try context.save()
        #expect(!ScheduleSync.safeDates(stage, next))
        let sync = ScheduleSync()
        sync.editors[UUID()] = stage.persistentModelID
        do {
            try await sync.commit(next, to: stage, context: context)
            Issue.record("Editor was ignored")
        } catch OfficialSchedule.Failure.conflict {}
        #expect(stage.officialSnapshot == nil && stage.startDate == date.addingTimeInterval(86400))
    }

    @Test func persistentStatesAndSignals() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        // The simulator owns temporary SQLite files until the last coordinator closes.
        let url = root.appending(path: "data.store")
        let database = try store(url)
        let context = database.mainContext
        let stage = Stage(name: "Round", startDate: .now, endDate: .now, notificationMode: .all, stageRemind5Minutes: true)
        stage.personalNote = "Private"
        context.insert(stage)
        try context.save()
        let next = edition()
        try next.apply(to: stage, context: context)
        let sync = ScheduleSync()
        let event = try #require(stage.scheduleEvents.first)
        let local = ScheduleEvent(title: "Private", plannedStart: event.plannedStart, plannedDuration: 5, stage: stage)
        context.insert(local)
        try context.save()
        let early = event.plannedStart.addingTimeInterval(-600)
        let alerts = NotificationManager.shared
        #expect(alerts.futureOffsets(for: event, now: early) == [5])
        for state in [ScheduleIndex.Item.State.cancelled, .withdrawn] {
            let signature = CarPlaySceneDelegate.scheduleSignature(stage)
            try await sync.transition(stage, to: state, context: context)
            #expect(stage.publicationState == state && stage.publicationWarning != nil)
            #expect(CarPlaySceneDelegate.scheduleSignature(stage) != signature)
            #expect(alerts.futureOffsets(for: event, now: early).isEmpty)
            #expect(alerts.futureOffsets(for: local, now: early) == [5])
            let reopened = try store(url)
            let saved = try #require(reopened.mainContext.fetch(FetchDescriptor<Stage>()).first)
            #expect(saved.publicationState == state && saved.personalNote == "Private")
            #expect(saved.scheduleEvents.count == 2)
            try await sync.commit(next, to: stage, context: context)
            #expect(stage.publicationState == .active && alerts.futureOffsets(for: event, now: early) == [5])
            #expect(alerts.futureOffsets(for: event, now: event.plannedStart).isEmpty)
        }
    }

    @Test func cleanupOnlyAfterCommitAndRestart() throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        // The simulator owns temporary SQLite files until the last coordinator closes.
        let vault = TrackVault(root: root.appending(path: "GPS"))
        let url = root.appending(path: "data.store")
        let db = try store(url)
        let context = db.mainContext
        let id = UUID(), live = UUID()
        var track = MotionTrack(source: .device)
        let now = Date()
        _ = track.add(MotionFix(latitude: 0, longitude: 0, time: now, accuracy: 3, speed: 0), now: now)
        for key in [id,live] { try vault.checkpoint(track, id: key) }
        let ended = SafetyCarPeriod(startedAt: now, endedAt: now)
        ended.localTrackID = id
        let active = SafetyCarPeriod(startedAt: now)
        active.localTrackID = live
        context.insert(ended)
        context.insert(active)
        try context.save()
        RemovalJournal.enqueue([id], in: context)
        context.delete(ended)
        _ = RemovalJournal.retry(context, vault: vault)
        #expect(vault.exists(id))
        context.rollback()
        #expect(try context.fetchCount(FetchDescriptor<LocalRemoval>()) == 0)
        let item = try #require(context.fetch(FetchDescriptor<SafetyCarPeriod>()).first { $0.localTrackID == id })
        RemovalJournal.enqueue([id,live], in: context)
        context.delete(item)
        try context.save()
        let failed = RemovalJournal.retry(context, vault: vault) { _ in throw BackupError.missing }
        #expect(!failed && vault.exists(id))
        let restarted = try store(url)
        _ = RemovalJournal.retry(restarted.mainContext, vault: vault)
        #expect(!vault.exists(id) && vault.exists(live))
        #expect(try restarted.mainContext.fetchCount(FetchDescriptor<LocalRemoval>()) == 1)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["RA_REVIEW_NETWORK"] != nil))
    func transportRejectsRedirectAndUnboundedBody() async throws {
        #expect(!ScheduleTransport.allowed(URL(string: "http://example.org/v2/schedules")!))
        #expect(!ScheduleTransport.allowed(URL(string: "https://example.org/v2/schedules")!))
        for path in ["redirect", "large"] {
            let url = URL(string: "http://127.0.0.1:18523/" + path)!
            do {
                _ = try await ScheduleTransport.load(URLRequest(url: url), session: .shared, limit: 32)
                Issue.record("Unexpected response")
            } catch let error as URLError {
                #expect(error.code == (path == "large" ? .dataLengthExceedsMaximum : .badServerResponse))
            }
        }
    }
}

private final class PublicationIndexStub: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "127.0.0.1" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        guard let url = request.url, url.lastPathComponent == "schedules" else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let state = url.path.hasPrefix("/active/") ? "active" : "withdrawn"
        let bytes = Data("""
        {"schemaVersion":2,"items":[{"id":"00000000-0000-0000-0000-000000000101",
        "versionId":"00000000-0000-0000-0000-000000000102","version":2,"state":"\(state)",
        "identity":{"seriesID":"series:70194439-d40c-4e1a-bbfa-a083f465a865","season":"2027",
        "stageID":"stage:00000000-0000-0000-0000-000000000065",
        "circuitID":"circuit:37b35f0b-ec54-4cb3-aa20-fd02576db602"}}]}
        """.utf8)
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: bytes)
        client?.urlProtocolDidFinishLoading(self)
    }
}

extension RemediationTests {
    @Test func unknownWithdrawalIsNotAnUnmatchedSchedule() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PublicationIndexStub.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let db = try ModelContainer(for: AppModelContainer.schema, configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
        let context = db.mainContext
        let sync = ScheduleSync()
        let withdrawn = URL(string: "http://127.0.0.1:18524/withdrawn")!
        let active = URL(string: "http://127.0.0.1:18524/active")!
        await sync.discover(context, base: withdrawn, session: session)
        #expect(try context.fetchCount(FetchDescriptor<Stage>()) == 0)
        #expect(sync.discoveryMessage == String(localized: "Проверка расписаний завершена"))
        await sync.discover(context, base: active, session: session)
        #expect(sync.discoveryMessage == String(localized: "Без привязки или обновления: \(1). Проверьте справочники и локальные изменения."))
        #expect(try context.fetchCount(FetchDescriptor<Stage>()) == 0)
    }
}
