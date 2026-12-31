import Foundation
import SwiftData

// The intent commits in the same store transaction as the removed object.
// GPS jobs are device-local. Only schedule exclusions are portable.
@Model
final class LocalRemoval {
    var trackID: UUID?
    var publicationID: UUID?
    var stageKey: String?
    var title: String = ""

    init(trackID: UUID) { self.trackID = trackID }
    init(exclusion: Exclusion) {
        publicationID = exclusion.id
        stageKey = exclusion.key
        title = exclusion.title
    }

    struct Exclusion: Codable, Equatable {
        let id: UUID
        let key: String?
        let title: String
    }

    var exclusion: Exclusion? {
        publicationID.map { Exclusion(id: $0, key: stageKey, title: title) }
    }
}

@MainActor
enum RemovalJournal {
    static func exclusions(_ context: ModelContext) throws -> [LocalRemoval] {
        guard context.container.schema.entitiesByName["LocalRemoval"] != nil else { return [] }
        return try context.fetch(FetchDescriptor<LocalRemoval>()).filter { $0.publicationID != nil }
    }

    static func exclude(_ stage: Stage, context: ModelContext) throws {
        guard let data = stage.officialSnapshot else { return }
        let receipt = try JSONDecoder().decode(OfficialSchedule.self, from: data)
        context.insert(LocalRemoval(exclusion: .init(id: receipt.id, key: stage.contentID, title: stage.name)))
    }

    static func enqueue(_ ids: [UUID], in context: ModelContext) {
        for id in Set(ids) { context.insert(LocalRemoval(trackID: id)) }
    }

    static var pendingMessage: String {
        String(localized: "Изменения сохранены. Очистка GPS будет повторена.")
    }

    @discardableResult
    static func retry(_ context: ModelContext, vault supplied: TrackVault? = nil,
                      remove: ((UUID) throws -> Void)? = nil) -> Bool {
        guard context.container.schema.entitiesByName["LocalRemoval"] != nil else { return true }
        let vault = supplied ?? .local
        // A separate context sees committed intents and references only.
        let disk = ModelContext(context.container)
        disk.autosaveEnabled = false
        do {
            let jobs = try disk.fetch(FetchDescriptor<LocalRemoval>()).filter { $0.trackID != nil }
            guard !jobs.isEmpty else { return true }
            var links = Set(try disk.fetch(FetchDescriptor<SafetyCarPeriod>()).compactMap(\.localTrackID))
            if supplied == nil {
                guard let live = try? AppStores.current.live.get(), live === context.container else { return false }
                links.formUnion(try AppStores.current.priorTracks())
            }
            var done = true
            for job in jobs {
                guard let id = job.trackID else { continue }
                guard !links.contains(id) else { done = false; continue }
                do {
                    if let remove { try remove(id) } else { try vault.remove(id) }
                    disk.delete(job)
                } catch { done = false }
            }
            if disk.hasChanges { try disk.save() }
            return done
        } catch { return false }
    }

    static func delete(_ stages: [Stage], championships: [Championship] = [], in context: ModelContext) throws -> Bool {
        let events = stages.flatMap(\.scheduleEvents)
        let periods = events.flatMap(\.safetyCarPeriods)
        guard !periods.contains(where: \.isActive) else { throw BackupError.active }
        let notifications = events.map(\.notificationID)
        do {
            for stage in stages { try exclude(stage, context: context) }
            enqueue(periods.compactMap(\.localTrackID), in: context)
            if championships.isEmpty { for stage in stages { context.delete(stage) } }
            else { for series in championships { context.delete(series) } }
            try context.save()
        } catch { context.rollback(); throw error }
        for id in notifications { NotificationManager.shared.removeNotifications(id: id) }
        PhoneWatchConnectivityManager.shared.sendPreferredStage()
        return retry(context)
    }
}
