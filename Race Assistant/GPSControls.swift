import SwiftUI
import SwiftData

struct GPSControls: View {
    let stage: Stage
    let active: SafetyCarPeriod?
    private let gps = DeploymentGPS.shared

    var body: some View {
        Section {
            if let active, gps.owns(active) {
                TimelineView(.periodic(from: .now, by: 1)) { tick in
                    Label(gps.status(active, now: tick.date), systemImage: "location.fill")
                }
                Button("Остановить запись GPS") { gps.stop() }
            } else if gps.recording {
                Text("Трек записывается для другого выезда")
            } else {
                if active?.localTrackID != nil {
                    Text("Частичный трек сохранён. Продолжение начнёт новый участок без пробега за перерыв.")
                }
                Toggle("Записать GPS для одного выезда", isOn: Binding(
                    get: { gps.armed(stage) },
                    set: { gps.arm(stage, enabled: $0) }
                ))
                if let active, gps.armed(stage) {
                    Button("Записывать текущий выезд") { gps.begin(active) }
                }
            }
            if let message = gps.message { Text(message).foregroundStyle(.secondary) }
        } header: {
            Text("GPS · по желанию")
        } footer: {
            Text("Запись продолжается в фоне и при блокировке. После перезапуска включите её снова. Трек входит в вашу резервную копию. Круги отмечайте вручную. Решение о выезде принимает Race Control.")
        }
    }
}

struct DeploymentTotals {
    var seconds = 0.0
    var timed = 0
    var meters = 0.0
    var measured = 0
    var missingTracks = 0
    var interrupted = 0

    init(_ periods: [SafetyCarPeriod], vault: TrackVault = .local) {
        for period in periods where !period.isActive {
            if let duration = period.elapsedSeconds {
                seconds += duration
                timed += 1
            }
            if let manual = period.correctedMeters {
                meters += manual
                measured += 1
            } else if let id = period.localTrackID {
                if let track = try? vault.read(id) {
                    if track.hasGaps { interrupted += 1 }
                    meters += track.meters
                    measured += 1
                } else { missingTracks += 1 }
            }
        }
    }
}

struct DeploymentSummary: View {
    let periods: [SafetyCarPeriod]
    var body: some View {
        let total = DeploymentTotals(periods)
        if total.timed > 0 {
            LabeledContent("Время · выездов \(total.timed)",
                           value: Duration.seconds(total.seconds).formatted(.time(pattern: .hourMinuteSecond)))
        }
        if total.measured > 0 {
            LabeledContent("Пробег · выездов \(total.measured)",
                           value: String(localized: "\((total.meters / 1000).formatted(.number.precision(.fractionLength(3)))) км"))
            Text("Ручная поправка заменяет пробег GPS. Пропуски сигнала не учитываются.")
                .font(.caption).foregroundStyle(.secondary)
        }
        if total.interrupted > 0 { Text("Треков с пропусками: \(total.interrupted)") }
        if total.missingTracks > 0 {
            Text("Недоступных треков на этом устройстве: \(total.missingTracks)").font(.caption)
        }
    }
}
