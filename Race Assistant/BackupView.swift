import SwiftUI
import SwiftData
import UniformTypeIdentifiers

private struct BackupFile: FileDocument {
    static var readableContentTypes: [UTType] { [.data] }
    let bytes: Data
    init(_ data: Data) { bytes = data }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw BackupError.damaged }
        bytes = data
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: bytes)
    }
}

struct RecoveryScreen: View {
    let stores: AppStores
    @State private var confirm = false
    @State private var warning = "Не удаляйте приложение. Проверьте свободное место и перезапустите приложение."
    var body: some View {
        ContentUnavailableView {
            Label("Не удалось открыть данные", systemImage: "externaldrive.badge.exclamationmark")
        } description: {
            Text(warning)
        } actions: {
            if stores.canUndo {
                Button("Открыть прежнюю базу") { confirm = true }
                    .alert("Вернуться к данным до восстановления?", isPresented: $confirm) {
                        Button("Вернуться") {
                            do { try stores.replace(with: nil) }
                            catch { warning = error.localizedDescription }
                        }
                        Button("Отмена", role: .cancel) {}
                    }
            }
        }
    }
}

struct BackupView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var file: BackupFile?
    @State private var eraseTracks = false
    @State private var exporting = false
    @State private var importing = false
    @State private var confirm = false
    @State private var input: Data?
    @State private var skipped = 0
    @State private var summary = ""
    @State private var status = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button("Сохранить в Файлы") {
                        do {
                            let backup = try PortableBackup.capture(context, defaults: .standard, allowMissing: true)
                            file = BackupFile(try backup.verifiedFile())
                            skipped = backup.unavailableTrackCount ?? 0
                            exporting = skipped == 0
                        } catch { status = "Не удалось создать копию. " + error.localizedDescription }
                    }
                    .disabled(DeploymentGPS.shared.recording)
                    .confirmationDialog("Нет файлов треков: \(skipped). Сохранить выезды без этих треков?", isPresented: Binding(
                        get: { skipped > 0 }, set: { if !$0 { skipped = 0 } }
                    ), titleVisibility: .visible) {
                        Button("Сохранить доступные данные") { exporting = true }
                        Button("Отмена", role: .cancel) { file = nil }
                    }
                } footer: {
                    Text("Копия содержит конфиденциальные данные, включая заметки и рабочие записи. Файл не зашифрован. Любой, у кого есть файл, сможет их прочитать. Выберите защищённое место вне папки приложения. Разрешения iOS и привязка часов не переносятся. В файл входят GPS-треки с координатами и временем. Остановите запись перед копированием. Удаление локальных треков не изменяет ранее сохранённые копии.")
                }
                Section {
                    Button("Выбрать копию для восстановления") { importing = true }
                    if AppStores.current.canUndo {
                        Button("Вернуть предыдущую базу") {
                            input = nil
                            summary = "Будет открыта предыдущая база."
                            confirm = true
                        }
                    }
                } footer: {
                    Text("Используйте только собственные файлы .rabackup. Перед заменой сохраните актуальную копию. Отключите CarPlay.")
                }
                Section("Данные GPS на iPhone") {
                    Button("Очистить локальные треки", role: .destructive) { eraseTracks = true }
                        .disabled(DeploymentGPS.shared.recording || AppStores.current.demo != nil)
                        .confirmationDialog("Удалить треки завершённых выездов и файлы без связей? Действующие выезды и предыдущая база защищены. Выезды и ручные поправки останутся.", isPresented: $eraseTracks, titleVisibility: .visible) {
                            Button("Удалить треки", role: .destructive) {
                                guard !DeploymentGPS.shared.recording, AppStores.current.demo == nil else { return }
                                do {
                                    let rows = try context.fetch(FetchDescriptor<SafetyCarPeriod>())
                                    let ended = rows.filter { !$0.isActive }
                                    let vault = TrackVault.local
                                    var candidates = Set(ended.compactMap(\.localTrackID))
                                    if FileManager.default.fileExists(atPath: vault.root.path) {
                                        let folders = try FileManager.default.contentsOfDirectory(atPath: vault.root.path)
                                        let linked = Set(rows.compactMap(\.localTrackID))
                                        let prior = try AppStores.current.priorTracks()
                                        let orphans = Set(folders.compactMap(UUID.init(uuidString:))).subtracting(linked).subtracting(prior)
                                        candidates.formUnion(orphans)
                                    }
                                    RemovalJournal.enqueue(Array(candidates), in: context)
                                    for item in ended { item.localTrackID = nil }
                                    try context.save()
                                    status = RemovalJournal.retry(context) ? String(localized: "Очистка завершена") : RemovalJournal.pendingMessage
                                } catch {
                                    context.rollback()
                                    status = String(localized: "Не удалось сохранить изменения. Треки сохранены.")
                                }
                            }
                        }
                }
                if !status.isEmpty { Text(status) }
            }
            .navigationTitle("Резервная копия")
            .toolbar { Button("Готово") { dismiss() } }
            .fileExporter(isPresented: $exporting, document: file, contentType: .data,
                          defaultFilename: "RaceAssistant-\(Int(Date.now.timeIntervalSince1970)).rabackup") { result in
                do { _ = try result.get(); status = "Резервная копия сохранена." }
                catch { status = "Файл не сохранён. " + error.localizedDescription }
                file = nil
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.data]) { result in
                do {
                    let url = try result.get()
                    let access = url.startAccessingSecurityScopedResource()
                    defer { if access { url.stopAccessingSecurityScopedResource() } }
                    let info = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
                    guard info.isRegularFile == true, let size = info.fileSize, size <= PortableBackup.limit
                    else { throw BackupError.limit }
                    let bytes = try Data(contentsOf: url)
                    let copy = try PortableBackup.decode(bytes)
                    summary = "Этапов: \(copy.counts["Stage"] ?? 0). Событий: \(copy.counts["ScheduleEvent"] ?? 0). Личных записей: \(copy.counts["PersonalPlan"] ?? 0)."
                    if copy.tracks == nil {
                        summary += String(localized: " Старый формат без GPS-точек. Доступны только сохранившиеся локальные треки.")
                    } else if let skipped = copy.unavailableTrackCount, skipped > 0 {
                        summary += String(localized: " Отсутствовало треков при создании копии: \(skipped).")
                    }
                    input = bytes
                    confirm = true
                } catch { status = "Копия не открыта. " + error.localizedDescription }
            }
            .alert("Заменить текущие данные?", isPresented: $confirm) {
                Button("Заменить", role: .destructive) {
                    do { try AppStores.current.replace(with: input) }
                    catch { status = "Замена не выполнена. " + error.localizedDescription }
                    input = nil
                }
                Button("Отмена", role: .cancel) { input = nil }
            } message: {
                Text(summary + " Записи и настройки заменятся без объединения. Можно вернуть только последнюю предыдущую базу. Новая замена изменит точку возврата.")
            }
        }
    }
}
