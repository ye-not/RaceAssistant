import Foundation
import SwiftData

/// Called once, before any coordinator opens the previous store. The old database,
/// WAL and external blobs remain in place. Activation is an atomic marker write,
/// never a destructive replacement or a fallback to an empty database.
@MainActor
struct StoreTransition {
    let source: URL
    let defaults: UserDefaults
    let domain: String
    private let files = FileManager.default
    private var parent: URL { source.deletingLastPathComponent() }
    private var destination: URL { parent.appendingPathComponent("RaceAssistant-020", isDirectory: true) }
    private var marker: URL { destination.appendingPathComponent("active") }
    private var preferences: URL { destination.appendingPathComponent("previous.plist") }
    private var database: URL { destination.appendingPathComponent(source.lastPathComponent) }

    enum Failure: Error { case incomplete }

    func previousPreferences() throws -> [String: Any] {
        let data = try Data(contentsOf: preferences)
        guard let values = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { throw Failure.incomplete }
        return values
    }

    private func requireDatabase(_ url: URL) throws {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, (values.fileSize ?? 0) > 0 else { throw Failure.incomplete }
    }

    func open(using create: (URL) throws -> ModelContainer) throws -> ModelContainer {
        try files.createDirectory(at: parent, withIntermediateDirectories: true)
        let names = try files.contentsOfDirectory(atPath: parent.path)
        let name = source.lastPathComponent
        let pending = destination.appendingPathComponent("pending")
        if names.contains(destination.lastPathComponent) {
            let entries = try files.contentsOfDirectory(atPath: destination.path)
            if entries.contains(marker.lastPathComponent) {
                guard try Data(contentsOf: marker) == Data(name.utf8) else { throw Failure.incomplete }
                try requireDatabase(database)
                return try create(database)
            }
            // Only a positively identified unpublished candidate may be discarded.
            guard try Data(contentsOf: pending) == Data(name.utf8) else { throw Failure.incomplete }
            try files.removeItem(at: destination)
        }

        // Staging is never active. An interrupted attempt can safely be retried.
        let staging = parent.appendingPathComponent(".RaceAssistant-020-staging", isDirectory: true)
        if names.contains(staging.lastPathComponent) { try files.removeItem(at: staging) }
        try files.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: staging) }
        let stored = defaults.persistentDomain(forName: domain) ?? [:]
        let bytes = try PropertyListSerialization.data(fromPropertyList: stored, format: .binary, options: 0)
        try bytes.write(to: staging.appendingPathComponent(preferences.lastPathComponent), options: .atomic)
        let support = "." + source.deletingPathExtension().lastPathComponent + "_SUPPORT"
        let components = names.filter { $0 == name || $0.hasPrefix(name + "-") || $0 == support }
        if !components.isEmpty {
            try requireDatabase(source)
            for part in components {
                try files.copyItem(at: parent.appendingPathComponent(part), to: staging.appendingPathComponent(part))
            }
        }
        try Data(name.utf8).write(to: staging.appendingPathComponent("pending"), options: .atomic)
        // Never move a directory containing a live SQLite connection.
        try files.moveItem(at: staging, to: destination)
        _ = try previousPreferences()
        let container = try create(database)
        try requireDatabase(database)
        _ = try container.mainContext.fetchCount(FetchDescriptor<Championship>())
        _ = try container.mainContext.fetchCount(FetchDescriptor<Stage>())
        _ = try container.mainContext.fetchCount(FetchDescriptor<ScheduleEvent>())
        try files.moveItem(at: pending, to: marker)
        return container
    }
}
