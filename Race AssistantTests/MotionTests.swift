import Foundation
import CryptoKit
import CoreLocation
import SwiftData
import Testing
@testable import Race_Assistant

@MainActor
struct MotionTests {
    private let epoch = Date(timeIntervalSince1970: 1_800_000_000)
    private func point(_ meters: Double, _ second: Int, speed: Double? = 10, accuracy: Double = 2) -> MotionFix {
        MotionFix(latitude: 0, longitude: meters * 180 / (.pi * 6_371_000),
                  time: epoch.addingTimeInterval(Double(second)), accuracy: accuracy, speed: speed)
    }

    @Test func routeStopsAndMissingFixes() {
        var track = MotionTrack(source: .simulator)
        for i in 0...100 {
            let fix = point(Double(i*10), i)
            let accepted = track.add(fix, now: fix.time)
            #expect(accepted)
        }
        #expect(abs(track.meters - 1000) < 0.001)
        for fix in [point(1001, 101, speed: 0), point(4000, 102), point(1010, 103, accuracy: 80),
                    point(1010, 99), point(.nan, 104), point(1020, 105, speed: 300)] {
            track.add(fix, now: fix.time)
        }
        #expect(track.points.count == 102 && abs(track.meters - 1000) < 0.001)
        #expect(track.speed(at: epoch.addingTimeInterval(109)) == nil)
        track.add(point(1400, 107), now: epoch.addingTimeInterval(114))
        track.add(point(1800, 115), now: epoch.addingTimeInterval(115))
        track.add(point(1810, 116), now: epoch.addingTimeInterval(116))
        #expect(abs(track.meters - 1010) < 0.001)
        track.gap()
        track.add(point(2300, 117), now: epoch.addingTimeInterval(117))
        #expect(track.points.last?.segmentStart == true && abs(track.meters - 1010) < 0.001)
    }

    @Test func permissionAndManualMode() {
        for status in [CLAuthorizationStatus.denied, .restricted, .notDetermined] {
            #expect(!DeploymentGPS.allowed(status, precise: true))
        }
        #expect(!DeploymentGPS.allowed(.authorizedWhenInUse, precise: false))
        #expect(DeploymentGPS.allowed(.authorizedWhenInUse, precise: true))
        let item = SafetyCarPeriod(startedAt: epoch, lapCount: 2)
        item.complete(at: epoch.addingTimeInterval(120))
        #expect(item.elapsedSeconds == 120 && !item.isActive && item.lapCount == 2)
    }

    @Test func vaultAndSegments() throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let vault = TrackVault(root: root)
        let id = UUID()
        var track = MotionTrack(source: .device)
        for i in 0...125 {
            let fix = point(Double(i*10), i)
            track.add(fix, now: fix.time)
            try vault.checkpoint(track, id: id)
        }
        var copy = try vault.read(id)
        #expect(copy.points.count == 126 && abs(copy.meters - 1250) < 0.001)
        copy.add(point(1700, 126), now: epoch.addingTimeInterval(126))
        #expect(copy.points.last?.segmentStart == true)
        var synthetic = SyntheticGPS()
        synthetic.setSpeed(36)
        synthetic.advance(5)
        synthetic.anomaly(jump: true)
        synthetic.anomaly(jump: false)
        #expect(synthetic.meters == 50 && synthetic.track.points.count == 6)
        #expect(throws: Error.self) { try vault.checkpoint(synthetic.track, id: id) }
        try vault.remove(id)
        #expect(throws: Error.self) { try vault.read(id) }
    }
}


extension MotionTests {
    @Test func portableTracksAndTotalsOnCleanInstall() throws {
        let config = ModelConfiguration(isStoredInMemoryOnly: true)
        let store = try ModelContainer(for: AppModelContainer.schema, configurations: [config])
        let context = store.mainContext
        let stage = Stage(name: "Round", startDate: epoch, endDate: epoch)
        let event = ScheduleEvent(title: "Race", plannedStart: epoch, plannedDuration: 20, stage: stage)
        event.isRace = true
        context.insert(stage)
        context.insert(event)
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let vault = TrackVault(root: root)
        let key = UUID()
        var track = MotionTrack(source: .device)
        for i in 0...10 {
            let fix = point(Double(i*10),i)
            track.add(fix, now: fix.time)
            try vault.checkpoint(track, id: key)
        }
        let gps = SafetyCarPeriod(startedAt: epoch, endedAt: epoch.addingTimeInterval(10),
                                  lapCount: 1, notes: "A", scheduleEvent: event)
        gps.localTrackID = key
        gps.circuitLengthMetersSnapshot = 3200
        context.insert(gps)
        let other = SafetyCarPeriod(startedAt: epoch.addingTimeInterval(30), endedAt: epoch.addingTimeInterval(60),
                                    lapCount: 2, scheduleEvent: event)
        other.correctedMeters = 220
        context.insert(other)
        try context.save()
        let stats = DeploymentTotals([gps,other], vault: vault)
        #expect(abs(stats.meters - 320) < 0.001 && stats.seconds == 40)
        #expect(gps.distanceKilometers == 3.2)
        var copy = try PortableBackup.capture(context, defaults: .standard, vault: vault)
        let bytes = try copy.verifiedFile()
        #expect(bytes.starts(with: Data("RaceAssistant/7\n".utf8)))
        #expect(copy.columns.keys.filter { $0.hasPrefix("SafetyCarPeriod.") }.count == 10)
        let target = try ModelContainer(for: AppModelContainer.schema, configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
        try PortableBackup.decode(bytes).populate(target.mainContext)
        let restored = try target.mainContext.fetch(FetchDescriptor<SafetyCarPeriod>())
        #expect(restored.count == 2 && restored.allSatisfy { $0.scheduleEvent?.title == "Race" })
        #expect(DeploymentTotals(restored, vault: vault).meters == stats.meters)
        let clean = root.appending(path: "Clean")
        let destination = TrackVault(root: clean.appending(path: "LocalTracks"))
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let stores = AppStores(root: clean, defaults: defaults, original: { target })
        try vault.remove(key)
        #expect(throws: Error.self) { try PortableBackup.capture(context, defaults: .standard, vault: vault) }
        let partial = try PortableBackup.capture(context, defaults: .standard, vault: vault, allowMissing: true)
        #expect(partial.unavailableTrackCount == 1)
        _ = try partial.verifiedFile()
        var invalid = copy
        invalid.tracks = [:]
        #expect(throws: Error.self) { try stores.replace(with: invalid.encoded()) }
        invalid.tracks = [key.uuidString: Data([1])]
        #expect(throws: Error.self) { try stores.replace(with: invalid.encoded()) }
        #expect(throws: Error.self) { try stores.replace(with: bytes) { throw BackupError.damaged } }
        #expect(try stores.live.get() === target)
        #expect(try FileManager.default.contentsOfDirectory(atPath: destination.root.path).isEmpty)
        try stores.replace(with: bytes)
        let reopened = AppStores(root: clean, defaults: defaults, original: { target })
        let rows = try reopened.live.get().mainContext.fetch(FetchDescriptor<SafetyCarPeriod>())
        let newID = try #require(rows.first { $0.notes == "A" }?.localTrackID)
        #expect(newID != key && rows.count == 2 && rows.allSatisfy { $0.scheduleEvent?.title == "Race" })
        #expect(try destination.read(newID).points == track.points)
        let totals = DeploymentTotals(rows, vault: destination)
        #expect(totals.meters == stats.meters && totals.seconds == 40 && totals.measured == 2)
        copy.tracks = nil
        let sixBody = try PropertyListEncoder().encode(copy)
        let six = Data("RaceAssistant/6\n".utf8) + Data(SHA256.hash(data: sixBody)) + sixBody
        let sixStore = try ModelContainer(for: AppModelContainer.schema, configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
        try PortableBackup.decode(six).populate(sixStore.mainContext)
        let sixRows = try sixStore.mainContext.fetch(FetchDescriptor<SafetyCarPeriod>())
        #expect(sixRows.contains { $0.localTrackID == key })
        #expect(DeploymentTotals(sixRows, vault: vault).meters == 220)
        try reopened.replace(with: six)
        let missingContext = try reopened.live.get().mainContext
        let absent = try missingContext.fetch(FetchDescriptor<SafetyCarPeriod>())
        #expect(absent.allSatisfy { $0.localTrackID == nil })
        _ = try PortableBackup.capture(missingContext, defaults: defaults, vault: destination).verifiedFile()
        try destination.install(track, as: key)
        try reopened.replace(with: six)
        let linked = try reopened.live.get().mainContext.fetch(FetchDescriptor<SafetyCarPeriod>())
        let cloned = try #require(linked.first { $0.notes == "A" }?.localTrackID)
        #expect(cloned != key)
        try destination.remove(cloned)
        #expect(try destination.read(key).points == track.points)
        let local = DeploymentTotals(restored, vault: vault)
        #expect(local.meters == 220 && local.missingTracks == 1 && local.seconds == 40)
        copy.columns.removeValue(forKey: "SafetyCarPeriod.localTrackID")
        copy.columns.removeValue(forKey: "SafetyCarPeriod.correctedMeters")
        let body = try PropertyListEncoder().encode(copy)
        let old = Data("RaceAssistant/5\n".utf8) + Data(SHA256.hash(data: body)) + body
        let legacy = try ModelContainer(for: AppModelContainer.schema, configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
        try PortableBackup.decode(old).populate(legacy.mainContext)
        let prior = try legacy.mainContext.fetch(FetchDescriptor<SafetyCarPeriod>())
        #expect(prior.count == 2 && prior.allSatisfy { $0.correctedMeters == nil && $0.localTrackID == nil })
        #expect(prior.first { $0.notes == "A" }?.distanceKilometers == 3.2)
    }

    @Test func manualAndMultipleDeployments() throws {
        let lab = try CockpitLab()
        lab.signal(.lost)
        lab.advance(600)
        lab.start()
        lab.lap(1)
        lab.advance(12)
        lab.finish()
        #expect(lab.totalMeters == 0 && lab.runs.first?.period?.elapsedSeconds == 12)
        lab.signal(.live)
        lab.start()
        lab.speed(72)
        lab.advance(10)
        lab.anomaly(jump: true)
        lab.anomaly(jump: false)
        lab.advance(10)
        lab.finish()
        #expect(lab.totalMeters == 400 && lab.totalLaps == 1 && lab.runs.count == 2)
        #expect(lab.runs.allSatisfy { $0.period?.localTrackID == nil })
    }
}

extension MotionTests {
    @Test func restoreActiveTrackNeverMutatesUndoStore() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        let root = URL.temporaryDirectory.appending(path: suite)
        defer { try? FileManager.default.removeItem(at: root); defaults.removePersistentDomain(forName: suite) }
        let vault = TrackVault(root: root.appending(path: "LocalTracks"))
        let key = UUID()
        var track = MotionTrack(source: .device)
        for i in 0...124 {
            let fix = point(Double(i*10),i)
            track.add(fix, now: fix.time)
            try vault.checkpoint(track, id: key)
        }
        let schema = AppModelContainer.schema
        let filename = ModelConfiguration(schema: schema).url.lastPathComponent
        let transition = StoreTransition(source: root.appendingPathComponent(filename), defaults: defaults, domain: suite)
        @MainActor func openStore() throws -> ModelContainer {
            try transition.open { url in
                let config = ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none)
                return try ModelContainer(for: schema, configurations: [config])
            }
        }
        let stores = AppStores(root: root, defaults: defaults, original: openStore)
        let context = try stores.live.get().mainContext
        let period = SafetyCarPeriod(startedAt: epoch, lapCount: 3)
        period.localTrackID = key
        context.insert(period)
        let file = try PortableBackup.capture(context, defaults: defaults, vault: vault).verifiedFile()
        period.complete(at: epoch.addingTimeInterval(130))
        try context.save()
        try stores.replace(with: file)
        let restored = try #require(stores.live.get().mainContext.fetch(FetchDescriptor<SafetyCarPeriod>()).first)
        let fork = try #require(restored.localTrackID)
        #expect(restored.isActive && fork != key)
        var resumed = try vault.read(fork)
        resumed.add(point(1500, 200), now: epoch.addingTimeInterval(200))
        try vault.checkpoint(resumed, id: fork)
        try stores.replace(with: nil)
        let prior = try #require(stores.live.get().mainContext.fetch(FetchDescriptor<SafetyCarPeriod>()).first)
        #expect(!prior.isActive && prior.localTrackID == key)
        #expect(try vault.read(key).points.count == 125)
        #expect(try vault.read(fork).points.count == 126)
        try vault.removeAll()
        #expect(!vault.exists(key) && !vault.exists(fork))
    }
}

extension MotionTests {
    @Test func unreliableIntervalDoesNotContributeDistance() {
        var track = MotionTrack(source: .device)
        for fix in [point(0, 0), point(10, 1), point(20, 2, accuracy: 80), point(30, 3), point(40, 4)] {
            _ = track.receive(fix, now: fix.time)
        }
        #expect(track.hasGaps && track.points.count == 4 && abs(track.meters - 20) < 0.001)
        _ = track.receive(point(10, 1), now: epoch.addingTimeInterval(4))
        #expect(track.speed(at: epoch.addingTimeInterval(4)) == 10)
    }

    @Test func interruptedCheckpointAndRestart() throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let vault = TrackVault(root: root)
        let id = UUID()
        var track = MotionTrack(source: .device)
        var saved = 0
        var writes = 0
        for i in 0...122 {
            let fix = point(Double(i*10), i)
            track.add(fix, now: fix.time)
            if track.shouldCheckpoint(after: saved) {
                try vault.checkpoint(track, id: id)
                saved = track.points.count
                writes += 1
            }
        }
        #expect(saved == 120 && writes == 25)
        var recovered = try vault.read(id)
        #expect(recovered.points.count == 120)
        let first = point(1430, 123)
        recovered.add(first, now: first.time)
        #expect(recovered.hasGaps && recovered.shouldCheckpoint(after: saved))
        try vault.checkpoint(recovered, id: id)
        let again = try vault.read(id)
        #expect(again.hasGaps && abs(again.meters - 1190) < 0.001)
        #expect(again.speed(at: first.time) == nil)
    }
}
