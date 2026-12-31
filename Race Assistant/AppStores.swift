import Combine
import UserNotifications
import Foundation
import SwiftData
import SwiftUI

@MainActor
final class AppStores: ObservableObject {
    static let current = AppStores(root: URL.applicationSupportDirectory, defaults: .standard,
                                   original: AppModelContainer.original)
    private let root: URL
    private let defaults: UserDefaults
    private let original: () throws -> ModelContainer
    private var marker: URL { root.appendingPathComponent("restore.plist") }
    private var state: State?
    private struct Store: Codable {
        let id: UUID?
        let preferences: BackupPreferences
    }
    private struct State: Codable {
        let token: UUID
        let active: Store
        let previous: Store
    }

    @Published private(set) var live: Result<ModelContainer, Error> = .failure(BackupError.missing)
    var demo: ModelContainer?
    var canUndo: Bool { state != nil }
    var usingRestoredStore: Bool { state?.active.id != nil }

    init(root: URL, defaults: UserDefaults, original: @escaping () throws -> ModelContainer) {
        self.root = root
        self.defaults = defaults
        self.original = original
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            if try FileManager.default.contentsOfDirectory(atPath: root.path).contains(marker.lastPathComponent) {
                let saved = try PropertyListDecoder().decode(State.self, from: Data(contentsOf: marker))
                state = saved
                let opened = try open(saved.active.id)
                activate(saved, opened)
            } else {
                guard defaults.string(forKey: "restore.token") == nil else { throw BackupError.missing }
                live = .success(try original())
            }
        } catch { live = .failure(error) }
    }

    private func open(_ id: UUID?, create: Bool = false) throws -> ModelContainer {
        guard let id else {
            if !create {
                let folder = root.appendingPathComponent("RaceAssistant-020")
                let name = ModelConfiguration(schema: AppModelContainer.schema).url.lastPathComponent
                guard try Data(contentsOf: folder.appendingPathComponent("active")) == Data(name.utf8),
                      FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path)
                else { throw BackupError.missing }
            }
            return try original()
        }
        let folder = root.appendingPathComponent(id.uuidString)
        let url = folder.appendingPathComponent("restored.store")
        if create {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        } else {
            guard (try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) > 0 else { throw BackupError.missing }
        }
        let schema = AppModelContainer.schema
        let config = ModelConfiguration(schema: schema, url: url, cloudKitDatabase: .none)
        let store = try ModelContainer(for: schema, configurations: [config])
        _ = try store.mainContext.fetchCount(FetchDescriptor<Stage>())
        return store
    }

    // Restoring twice can leave older stores on disk outside the undo pair.
    // Read every retained store before removing anything from the shared vault.
    func retainedStores() throws -> [ModelContainer] {
        var ids = Set<UUID>()
        if let prior = state?.previous.id { ids.insert(prior) }
        let folders = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        for folder in folders {
            guard let id = UUID(uuidString: folder.lastPathComponent), id != state?.active.id else { continue }
            let values = try folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values.isSymbolicLink != true else { throw BackupError.damaged }
            guard values.isDirectory == true else { continue }
            if try FileManager.default.contentsOfDirectory(atPath: folder.path).contains("restored.store") {
                ids.insert(id)
            }
        }
        var result = try ids.map { try open($0) }
        if state?.active.id != nil { result.append(try open(nil)) }
        return result
    }

    func priorTracks() throws -> Set<UUID> {
        var links = Set<UUID>()
        for store in try retainedStores() {
            links.formUnion(try ModelContext(store).fetch(FetchDescriptor<SafetyCarPeriod>()).compactMap(\.localTrackID))
        }
        return links
    }

    private(set) var checkedRetainedJobs = false
    func markRetainedJobsChecked() { checkedRetainedJobs = true }

    private func activate(_ next: State, _ container: ModelContainer) {
        if defaults.string(forKey: "restore.token") != next.token.uuidString {
            next.active.preferences.apply(defaults)
            defaults.set(next.token.uuidString, forKey: "restore.token")
        }
        checkedRetainedJobs = false
        state = next
        live = .success(container)
    }

    func rebuildRemindersIfNeeded(_ context: ModelContext) async {
        guard let token = state?.token.uuidString, defaults.string(forKey: "restored.reminders") != token,
              let plans = try? context.fetch(FetchDescriptor<PersonalPlan>()),
              let stages = try? context.fetch(FetchDescriptor<Stage>()) else { return }
        let center = UNUserNotificationCenter.current()
        let pending = await center.pendingNotificationRequests()
        guard token == state?.token.uuidString else { return }
        center.removePendingNotificationRequests(withIdentifiers: pending.map(\.identifier).filter { $0.hasPrefix("raceassistant-") })
        var success = true
        for stage in stages where stage.notificationMode != .none || stage.isInterested {
            guard token == state?.token.uuidString else { return }
            if !(await NotificationManager.shared.restoreFallback(for: stage)) { success = false }
        }
        for plan in plans where plan.remind {
            guard token == state?.token.uuidString else { return }
            if !(await NotificationManager.shared.updatePlan(plan)) { success = false }
        }
        guard token == state?.token.uuidString else { return }
        if success { defaults.set(token, forKey: "restored.reminders") }
    }

    // Only the marker is replaced. A crash before it commits leaves the old
    // store selected. A crash after it commits replays the settings at launch.
    func replace(with file: Data?, beforeCommit: () throws -> Void = {}) throws {
        guard !DeploymentGPS.shared.recording, demo == nil, !CarPlayDiagnostics.shared.connected else { throw BackupError.active }
        if case .success(let current) = live { try current.mainContext.save() }
        else if file != nil { throw BackupError.missing }
        var unpublished: URL?
        var copies = [UUID]()
        let vault = TrackVault(root: root.appending(path: "LocalTracks"))
        defer {
            if let unpublished {
                for key in copies { try? vault.remove(key) }
                try? FileManager.default.removeItem(at: unpublished)
            }
        }
        let previous = Store(id: state?.active.id, preferences: BackupPreferences(defaults))
        let candidate: ModelContainer
        let active: Store
        if let file {
            let backup = try PortableBackup.decode(file)
            let id = UUID()
            candidate = try open(id, create: true)
            unpublished = root.appendingPathComponent(id.uuidString)
            try backup.populate(candidate.mainContext)
            // Do not append to a track also referenced by the previous store.
            for period in try candidate.mainContext.fetch(FetchDescriptor<SafetyCarPeriod>()) {
                guard let original = period.localTrackID else { continue }
                if backup.tracks != nil {
                    let key = UUID()
                    guard !vault.exists(key) else { throw BackupError.damaged }
                    copies.append(key)
                    try vault.install(backup.archivedTrack(original), as: key)
                    period.localTrackID = key
                } else if try vault.available(original) {
                    let key = UUID()
                    copies.append(key)
                    try vault.duplicate(original, as: key)
                    period.localTrackID = key
                } else {
                    period.localTrackID = nil
                }
            }
            try candidate.mainContext.save()
            active = Store(id: id, preferences: backup.preferences)
        } else {
            guard let prior = state?.previous else { throw BackupError.missing }
            active = prior
            candidate = try open(prior.id)
        }
        let next = State(token: UUID(), active: active, previous: previous)
        try beforeCommit()
        try PropertyListEncoder().encode(next).write(to: marker, options: .atomic)
        unpublished = nil
        if self === Self.current { DeploymentGPS.shared.stop() }
        activate(next, candidate)
    }
}
