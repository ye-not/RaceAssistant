import Foundation
import CoreLocation
import SwiftData
import Observation
import UIKit

@MainActor @Observable
final class DeploymentGPS: NSObject, CLLocationManagerDelegate {
    static let shared = DeploymentGPS()
    private var manager: CLLocationManager?
    private var armedStage: PersistentIdentifier?
    private var period: SafetyCarPeriod?
    private var track = MotionTrack(source: .device)
    private var saved = 0
    private var acceptingSince = Date.distantFuture
    private(set) var message: String?
    private(set) var recording = false
    private(set) var paused = false

    static func allowed(_ status: CLAuthorizationStatus, precise: Bool) -> Bool {
        precise && (status == .authorizedWhenInUse || status == .authorizedAlways)
    }

    func armed(_ stage: Stage) -> Bool { armedStage == stage.persistentModelID }
    func owns(_ item: SafetyCarPeriod) -> Bool { recording && period === item }
    func speed(_ item: SafetyCarPeriod, now: Date) -> Double? {
        guard owns(item), item.isActive, !paused else { return nil }
        return track.speed(at: now)
    }

    func status(_ item: SafetyCarPeriod, now: Date) -> String {
        guard owns(item) else { return String(localized: "Ручной режим") }
        if paused { return String(localized: "Откройте приложение для запуска GPS") }
        guard let last = track.points.last?.fix, last.time >= acceptingSince,
              now.timeIntervalSince(last.time) <= 5, message == nil else {
            return String(localized: "Ожидание GPS")
        }
        return String(localized: "GPS · ±\(Int(last.accuracy)) м · \(Int(track.meters)) м")
    }

    // This is the only permission entry point, called from the iPhone panel.
    func arm(_ stage: Stage, enabled: Bool) {
        guard !recording, AppStores.current.demo == nil else { return }
        manager?.delegate = nil
        manager = nil
        message = nil
        armedStage = enabled ? stage.persistentModelID : nil
        guard enabled else { return }
        let manager = CLLocationManager()
        self.manager = manager
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.activityType = .automotiveNavigation
        if manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() }
        else { checkPermission(manager) }
    }

    private func checkPermission(_ manager: CLLocationManager) {
        guard manager.authorizationStatus != .notDetermined else { return }
        if !Self.allowed(manager.authorizationStatus, precise: manager.accuracyAuthorization == .fullAccuracy) {
            stop()
            message = String(localized: "Нет доступа к точной геопозиции. Доступен ручной учёт.")
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in
            if let current = self.manager { self.checkPermission(current) }
        }
    }

    func begin(_ item: SafetyCarPeriod) {
        guard let stage = item.scheduleEvent?.stage, armed(stage), !recording, item.isActive,
              let context = item.modelContext, let live = try? AppStores.current.live.get(),
              context === live.mainContext, AppStores.current.demo == nil,
              let manager else { return }
        armedStage = nil
        guard Self.allowed(manager.authorizationStatus, precise: manager.accuracyAuthorization == .fullAccuracy)
        else { message = String(localized: "GPS недоступен. Выезд сохранён без записи трека."); return }
        do {
            if let id = item.localTrackID {
                track = try TrackVault.local.read(id)
            } else {
                track = MotionTrack(source: .device)
            }
            saved = track.points.count
            paused = true
            period = item
            recording = true
            message = nil
            resume()
        } catch { message = String(localized: "Не удалось открыть трек. Ручной учёт сохранён.") }
    }

    func flush() {
        guard recording, saved < track.points.count, let period, period.modelContext != nil, !period.isDeleted, let key = period.localTrackID else { return }
        do {
            try TrackVault.local.checkpoint(track, id: key)
            saved = track.points.count
        } catch {
            reset()
            message = String(localized: "Запись GPS остановлена. Последние точки не сохранены.")
        }
    }

    func resume() {
        guard recording else { return }
        guard period?.modelContext != nil, period?.isDeleted == false, period?.isActive == true, AppStores.current.demo == nil else { stop(); return }
        guard paused, UIApplication.shared.applicationState != .background, let manager else { return }
        manager.allowsBackgroundLocationUpdates = true
        manager.showsBackgroundLocationIndicator = true
        manager.pausesLocationUpdatesAutomatically = false
        acceptingSince = .now
        paused = false
        manager.startUpdatingLocation()
    }

    func stop(discardPending: Bool = false) {
        if !discardPending { flush() }
        if recording || manager != nil { reset() }
    }

    private func reset() {
        manager?.stopUpdatingLocation()
        manager?.allowsBackgroundLocationUpdates = false
        saved = 0
        manager?.delegate = nil
        manager = nil
        recording = false
        paused = false
        period = nil
        armedStage = nil
        track = MotionTrack(source: .device)
        message = nil
    }

    func stopIfFinished() {
        if recording && (period?.modelContext == nil || period?.isDeleted == true || period?.isActive != true) {
            stop()
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        Task { @MainActor in
            guard self.manager === manager else { return }
            for value in locations { self.accept(value) }
        }
    }

    private func accept(_ value: CLLocation) {
        stopIfFinished()
        guard AppStores.current.demo == nil, let manager, Self.allowed(manager.authorizationStatus,
              precise: manager.accuracyAuthorization == .fullAccuracy) else { stop(); return }
        guard recording, !paused, let period, let context = period.modelContext,
              value.timestamp >= acceptingSince, value.sourceInformation?.isSimulatedBySoftware != true,
              let live = try? AppStores.current.live.get(), context === live.mainContext else { return }
        let fix = MotionFix(latitude: value.coordinate.latitude, longitude: value.coordinate.longitude,
                            time: value.timestamp, accuracy: value.horizontalAccuracy,
                            speed: value.speed < 0 ? nil : value.speed)
        guard track.receive(fix, now: .now) else {
            if track.points.last.map({ fix.time > $0.fix.time && fix.time <= Date.now }) == true {
                message = String(localized: "Ожидание достоверной позиции")
                flush()
            }
            return
        }
        message = nil
        guard track.shouldCheckpoint(after: saved) else { return }
        let key = period.localTrackID ?? UUID()
        do {
            try TrackVault.local.checkpoint(track, id: key)
            if period.localTrackID == nil {
                period.localTrackID = key
                do { try context.save() }
                catch {
                    period.localTrackID = nil
                    try? TrackVault.local.remove(key)
                    throw error
                }
            }
            saved = track.points.count
        } catch {
            reset()
            message = String(localized: "Запись GPS остановлена. Проверьте свободное место.")
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor in
            guard self.manager === manager, self.recording else { return }
            if (error as? CLError)?.code == .denied {
                self.stop()
                self.message = String(localized: "Доступ к GPS прекращён")
                return
            }
            self.flush()
            guard self.recording else { return }
            self.track.gap()
            self.message = String(localized: "Нет сигнала GPS")
        }
    }
}
