import Foundation
import CoreLocation

/// Distances are accumulated between accepted fixes within one segment only.
struct MotionFix: Codable, Equatable {
    let latitude, longitude: Double
    let time: Date
    let accuracy: Double
    let speed: Double?

    var valid: Bool {
        (-90...90).contains(latitude) && (-180...180).contains(longitude)
            && (0...35).contains(accuracy) && time.timeIntervalSince1970.isFinite
            && (speed.map { (0...110).contains($0) } ?? true)
    }

    func distance(to other: Self) -> Double {
        let scale = Double.pi / 180
        let a = sin((other.latitude - latitude) * scale / 2)
        let b = sin((other.longitude - longitude) * scale / 2)
        let h = a*a + cos(latitude*scale) * cos(other.latitude*scale) * b*b
        return 12_742_000 * asin(sqrt(min(1, max(0, h))))
    }
}

struct MotionTrack: Codable {
    enum Source: String, Codable { case device, simulator }
    struct Point: Codable, Equatable {
        let fix: MotionFix
        let segmentStart: Bool
    }
    let source: Source
    private(set) var points = [Point]()
    private(set) var meters = 0.0
    private var interrupted = true

    mutating func gap() { interrupted = true }

    @discardableResult
    mutating func add(_ fix: MotionFix, now: Date) -> Bool {
        guard fix.valid, (0...5).contains(now.timeIntervalSince(fix.time)) else { return false }
        var first = interrupted
        if let prior = points.last?.fix {
            let dt = fix.time.timeIntervalSince(prior.time)
            guard dt > 0 else { return false }
            first = first || dt > 5
            if !first {
                let distance = prior.distance(to: fix)
                guard distance <= 110 * dt else { return false }
                let stopped = fix.speed.map { $0 < 0.8 } ?? false
                if !stopped && distance >= max(0.5, (fix.accuracy + prior.accuracy) * 0.35) {
                    meters += distance
                }
            }
        }
        points.append(Point(fix: fix, segmentStart: first))
        interrupted = false
        return true
    }

    // A rejected current measurement breaks continuity. A delayed duplicate does not.
    mutating func receive(_ fix: MotionFix, now: Date) -> Bool {
        if add(fix, now: now) { return true }
        if let prior = points.last?.fix, fix.time > prior.time, fix.time <= now { gap() }
        return false
    }

    var hasGaps: Bool { points.dropFirst().contains { $0.segmentStart } }

    // Persist the first fix and every full block before advancing to the next file.
    func shouldCheckpoint(after saved: Int) -> Bool {
        guard points.count > saved else { return false }
        return saved == 0 || points.count.isMultiple(of: TrackVault.block)
            || points.count - saved >= 5 || points.last?.segmentStart == true
            || points[points.count-1].fix.time.timeIntervalSince(points[saved-1].fix.time) >= 5
    }

    func speed(at now: Date) -> Double? {
        guard !interrupted, let last = points.last?.fix,
              (0...5).contains(now.timeIntervalSince(last.time)) else { return nil }
        return last.speed
    }

}

/// Local paths are derived only from UUIDs, never imported from a backup.
struct TrackVault {
    let root: URL
    static let local = Self(root: URL.applicationSupportDirectory.appending(path: "LocalTracks"))
    private func url(_ id: UUID) -> URL { root.appending(path: id.uuidString) }

    static let block = 120
    private struct Block: Codable {
        let id: UUID
        let number: Int
        let meters: Double
        let points: [MotionTrack.Point]
    }

    func read(_ id: UUID) throws -> MotionTrack {
        let folder = url(id)
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
            .filter { $0.hasSuffix(".points") }
        guard !names.isEmpty else { throw BackupError.missing }
        var track = MotionTrack(source: .device)
        for index in names.indices {
            let bytes = try Data(contentsOf: folder.appending(path: "\(index).points"))
            let part = try PropertyListDecoder().decode(Block.self, from: bytes)
            guard part.id == id, part.number == index, (1...Self.block).contains(part.points.count),
                  index == names.count - 1 || part.points.count == Self.block else { throw BackupError.damaged }
            for point in part.points {
                if point.segmentStart { track.gap() }
                guard track.add(point.fix, now: point.fix.time),
                      track.points.last?.segmentStart == point.segmentStart else { throw BackupError.damaged }
            }
            guard abs(track.meters - part.meters) < 0.01 else { throw BackupError.damaged }
        }
        track.gap()
        return track
    }

    // Only the open tail is replaced. Never rewrite a whole drive for each fix.
    func checkpoint(_ track: MotionTrack, id: UUID) throws {
        guard track.source == .device, !track.points.isEmpty else { throw BackupError.damaged }
        var folder = url(id)
        if track.points.count == 1 {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var policy = URLResourceValues()
            policy.isExcludedFromBackup = true
            try folder.setResourceValues(policy)
        }
        let number = (track.points.count - 1) / Self.block
        let part = Block(id: id, number: number, meters: track.meters,
                         points: Array(track.points[(number * Self.block)...]))
        try PropertyListEncoder().encode(part).write(to: folder.appending(path: "\(number).points"),
                                                     options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    func duplicate(_ id: UUID, as newID: UUID) throws {
        let saved = try read(id)
        try install(saved, as: newID)
    }

    struct Archive: Codable {
        let id: UUID
        let points: [MotionTrack.Point]
        let meters: Double

        init(id: UUID, track: MotionTrack) throws {
            guard track.source == .device else { throw BackupError.damaged }
            self.id = id
            points = track.points
            meters = track.meters
        }

        func validated(for expected: UUID) throws -> MotionTrack {
            guard id == expected, !points.isEmpty else { throw BackupError.damaged }
            var replay = MotionTrack(source: .device)
            for point in points {
                if point.segmentStart { replay.gap() }
                guard replay.add(point.fix, now: point.fix.time),
                      replay.points.last?.segmentStart == point.segmentStart else { throw BackupError.damaged }
            }
            guard abs(replay.meters - meters) < 0.01 else { throw BackupError.damaged }
            replay.gap()
            return replay
        }
    }

    func install(_ saved: MotionTrack, as newID: UUID) throws {
        guard saved.source == .device, !exists(newID) else { throw BackupError.damaged }
        var clone = MotionTrack(source: .device)
        for (index, point) in saved.points.enumerated() {
            if point.segmentStart { clone.gap() }
            guard clone.add(point.fix, now: point.fix.time) else { throw BackupError.damaged }
            if index == 0 || (index + 1).isMultiple(of: Self.block) || index == saved.points.count - 1 {
                try checkpoint(clone, id: newID)
            }
        }
        let check = try read(newID)
        guard saved.points == check.points, abs(saved.meters - check.meters) < 0.01
        else { throw BackupError.damaged }
    }

    func available(_ id: UUID) throws -> Bool {
        do {
            let values = try url(id).resourceValues(forKeys: [.isDirectoryKey])
            guard values.isDirectory == true else { throw BackupError.damaged }
            return true
        } catch CocoaError.fileReadNoSuchFile { return false }
          catch CocoaError.fileNoSuchFile { return false }
    }

    func exists(_ id: UUID) -> Bool { FileManager.default.fileExists(atPath: url(id).path) }

    func removeAll() throws {
        if FileManager.default.fileExists(atPath: root.path) {
            try FileManager.default.removeItem(at: root)
        }
    }

    func remove(_ id: UUID) throws {
        do { try FileManager.default.removeItem(at: url(id)) }
        catch CocoaError.fileNoSuchFile { return }
    }
}
