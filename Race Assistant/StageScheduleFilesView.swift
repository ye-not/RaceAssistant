import SwiftUI
import SwiftData
import UniformTypeIdentifiers

struct StageScheduleFilesView: View {
    @Environment(\.modelContext) private var modelContext
    let stage: Stage
    @State private var showingImporter = false
    @State private var showingExporter = false
    @State private var exportDocument = JSONExportDocument(data: Data())
    @State private var message: String?

    #if DEBUG && targetEnvironment(simulator)
    @State private var scheduleKey = ""
    @State private var preview: OfficialSchedule?
    @State private var previewBase: Data?
    @State private var loading = false

    private func checkLocalServer() async {
        loading = true
        defer { loading = false }
        do {
            let base = stage.officialSnapshot
            let previous = try base.map { try JSONDecoder().decode(OfficialSchedule.self, from: $0) }
            guard let id = previous?.id ?? UUID(uuidString: scheduleKey) else {
                message = "Укажите UUID расписания."
                return
            }
            let value = try await OfficialSchedule.fetch(from: URL(string: "http://127.0.0.1:58405")!,
                                                         id: id, previous: previous)
            guard previous != nil || UUID(uuidString: scheduleKey) == id else { return }
            if value == previous {
                message = "Установлена последняя версия."
            } else {
                previewBase = base
                preview = value
            }
        } catch {
            message = "Не удалось получить проверенную версию. Локальное расписание сохранено."
        }
    }

    private func applyPreview(_ value: OfficialSchedule) {
        do {
            guard previewBase == stage.officialSnapshot else {
                preview = nil
                message = "Расписание уже изменилось. Проверьте обновления ещё раз."
                return
            }
            let summary = try value.applyWithSummary(to: stage, context: modelContext)
            preview = nil
            message = summary.isEmpty ? "Версия сохранена на устройстве."
                : "Изменения для вас\n" + summary.joined(separator: "\n")
            PhoneWatchConnectivityManager.shared.sendPreferredStage()
            Task { await NotificationManager.shared.rescheduleNotifications(for: stage) }
        } catch {
            message = "Обновление не применено. Проверьте версию и локальные правки."
        }
    }
    #endif

    private var bundledURL: URL? { Self.bundle(for: stage) }

    static func bundle(for stage: Stage) -> URL? {
        guard let seedURL = Bundle.main.url(forResource: "RaceAssistantSeed", withExtension: "json"),
              let data = try? Data(contentsOf: seedURL),
              let seed = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let names = seed["scheduleFiles"] as? [String] else { return nil }
        for name in names {
            guard let url = Bundle.main.url(forResource: name, withExtension: "json"),
                  let data = try? Data(contentsOf: url),
                  let file = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let schedules = file["scheduleImports"] as? [[String: Any]] else { continue }
            if schedules.contains(where: {
                $0["stageName"] as? String == stage.name &&
                $0["seriesName"] as? String == stage.season?.championship?.name &&
                ($0["seasonYear"] as? Int == stage.season?.year || $0["seasonName"] as? String == stage.season?.displayName)
            }) { return url }
        }
        return nil
    }

    var body: some View {
        List {
            #if DEBUG && targetEnvironment(simulator)
            Section("Тестовый сервер на этом Mac") {
                if stage.officialSnapshot == nil {
                    TextField("UUID расписания", text: $scheduleKey)
                        .autocorrectionDisabled().textInputAutocapitalization(.never).disabled(loading)
                        .onChange(of: scheduleKey) { preview = nil }
                }
                Button("Проверить обновления") {
                    preview = nil
                    Task { await checkLocalServer() }
                }.disabled(loading)
                if let value = preview {
                    Text("\(value.series) · \(value.stage) · \(value.day) · \(value.zone)")
                    ForEach(value.rows, id: \.id) { row in
                        VStack(alignment: .leading) {
                            Text("\(row.start)–\(row.end) · \(row.title)")
                            Text(([row.venue] + row.roles + row.classes).filter { !$0.isEmpty }.joined(separator: " · "))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Button("Применить версию \(value.version) к этапу «\(stage.name)»") { applyPreview(value) }
                }
            }
            #endif
            Section {
                Button("Скачать JSON этого этапа") { export() }
                Button("Загрузить JSON этого этапа") { showingImporter = true }
                if let url = bundledURL {
                    Text(bundleDescription(url)).font(.caption).foregroundStyle(.secondary)
                    if bundledEventCount(url) > 0 {
                        Button("Загрузить расписание из приложения") { importFile(url) }
                    }
                    if let metadata = metadata(url) {
                        if let notes = metadata["sourceNotes"] as? String { Text(notes).font(.caption).foregroundStyle(.secondary) }
                        if let source = metadata["sourceURL"] as? String, let sourceURL = URL(string: source) {
                            Link("Официальный источник", destination: sourceURL)
                        }
                    }
                }
            } header: {
                Text(stage.name)
            } footer: {
                Text("Загрузка обновляет только этот этап. Роль, настройки и записи SC сохраняются. Если гонку с записями SC нельзя сопоставить, обновление отменяется.")
            }
        }
        .navigationTitle("Расписание этапа")
        .fileImporter(isPresented: $showingImporter, allowedContentTypes: [.json]) { result in
            switch result {
            case .success(let url): importFile(url)
            case .failure(let error): message = error.localizedDescription
            }
        }
        .fileExporter(isPresented: $showingExporter, document: exportDocument, contentType: .json,
                      defaultFilename: "RaceAssistant_\(stage.name).json") { result in
            switch result {
            case .success: message = "Файл этапа сохранён"
            case .failure(let error): message = error.localizedDescription
            }
        }
        .alert("Расписание", isPresented: Binding(
            get: { message != nil }, set: { if !$0 { message = nil } }
        )) { Button("OK") { message = nil } } message: { Text(message ?? "") }
    }
    private func metadata(_ url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
    private func bundledEventCount(_ url: URL) -> Int {
        let schedules = metadata(url)?["scheduleImports"] as? [[String: Any]] ?? []
        return schedules.filter { $0["stageName"] as? String == stage.name }
            .reduce(0) { $0 + (($1["events"] as? [[String: Any]])?.count ?? 0) }
    }

    private func bundleDescription(_ url: URL) -> String {
        guard let data = try? Data(contentsOf: url),
              let file = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return "" }
        if let version = file["sourceVersion"] as? Int, let date = file["sourceDate"] as? String {
            return "В приложении: версия \(version) от \(date)"
        }
        return "В приложении: \(url.deletingPathExtension().lastPathComponent)"
    }
    private func export() {
        do {
            exportDocument = JSONExportDocument(data: try SeedDataImporter.exportCurrentJSON(modelContext: modelContext, stage: stage))
            showingExporter = true
        } catch { message = error.localizedDescription }
    }
    private func importFile(_ url: URL) {
        do {
            let result = try SeedDataImporter.importExternalJSON(from: url, modelContext: modelContext, expectedStage: stage)
            message = "Обновлено событий: \(result.eventCount)"
        } catch { message = error.localizedDescription }
    }
}
