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

    @ObservedObject private var sync = ScheduleSync.shared
    @State private var scheduleKey = ""
    @State private var preview: OfficialSchedule?
    @State private var loading = false

    @State private var previewToken = UUID()
    @State private var visible = false

    private func closePreview() {
        sync.endPreview(previewToken)
        previewToken = UUID()
        preview = nil
    }

    private func checkServer() async {
        guard visible, !loading else { return }
        closePreview()
        let token = previewToken
        loading = true
        defer {
            loading = false
            if preview == nil { sync.endPreview(token) }
        }
        do {
            guard let endpoint = ContentAPI.endpoint("") else { return }
            guard stage.officialSnapshot == nil, let id = UUID(uuidString: scheduleKey) else { return }
            sync.beginPreview(token, stage: stage, publication: id)
            let value = try await OfficialSchedule.fetch(from: endpoint, id: id)
            guard token == previewToken, stage.officialSnapshot == nil, UUID(uuidString: scheduleKey) == id else { return }
            preview = value
        } catch {
            previewStatus = ScheduleSync.message(error)
        }
    }

    private func applyPreview(_ value: OfficialSchedule) async {
        guard visible, preview == value, let base = ContentAPI.endpoint(""), !loading else { return }
        let token = previewToken
        loading = true
        defer { loading = false }
        do {
            let updated = try await sync.confirm(value, stage: stage, context: modelContext, base: base, previewToken: token)
            guard token == previewToken else { return }
            preview = updated
            if updated == nil { closePreview() }
            previewStatus = preview == nil ? nil : String(localized: "Редакция изменилась. Проверьте её и подтвердите заново.")
        } catch {
            guard token == previewToken else { return }
            closePreview()
            previewStatus = ScheduleSync.message(error)
        }
    }
    @State private var previewStatus: String?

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
            Section("Официальное расписание") {
                if let warning = stage.publicationWarning { Text(warning).foregroundStyle(.orange) }
                if ContentAPI.endpoint("") == nil {
                    Label("Сервер не настроен. Доступны локальные данные", systemImage: "internaldrive")
                        .font(.footnote).foregroundStyle(.secondary)
                } else if stage.officialSnapshot == nil {
                    Button("Найти опубликованные расписания") {
                        if let base = ContentAPI.endpoint("") {
                            Task { await sync.discover(modelContext, base: base) }
                        }
                    }.disabled(sync.discovering)
                    if let message = sync.discoveryMessage { Text(message).font(.footnote) }
                    if let suggested = sync.suggestions[stage.persistentModelID] {
                        Button("Сравнить с найденной публикацией") {
                            scheduleKey = suggested.uuidString
                            Task { await checkServer() }
                        }.disabled(loading)
                    }
                    DisclosureGroup("Диагностика подключения") {
                        TextField("UUID расписания", text: $scheduleKey)
                            .autocorrectionDisabled().textInputAutocapitalization(.never).disabled(loading)
                            .onChange(of: scheduleKey) { if !loading { closePreview() }; previewStatus = nil }
                        Button("Проверить публикацию") {
                            preview = nil
                            previewStatus = nil
                            Task { await checkServer() }
                        }.disabled(loading || UUID(uuidString: scheduleKey) == nil)
                    }

                } else {
                    Button("Обновить расписание") {
                        Task { await sync.refresh(stage, context: modelContext, manual: true) }
                    }.disabled(sync.busy.contains(stage.persistentModelID))
                    if let status = sync.status[stage.persistentModelID] { Text(status).font(.footnote) }
                }
                if let previewStatus { Text(previewStatus).font(.footnote) }
                if loading || sync.busy.contains(stage.persistentModelID) { ProgressView("Проверяем расписание…") }
                if let last = sync.last(stage) {
                    Text("Последняя проверка · \(last.formatted())").font(.footnote)
                }
                if let receipt = ScheduleReceipt.read(stage.officialSnapshot), !receipt.changes.isEmpty {
                    DisclosureGroup("Изменения · \(receipt.received.formatted())") {
                        ForEach(receipt.changes) { change in
                            VStack(alignment: .leading) {
                                if let before = change.before { Text("Было · \(before.text)") }
                                else if change.restored { Text("Восстановлено после отмены") }
                                else { Text("Добавлено") }
                                if let after = change.after { Text("Стало · \(after.text)") }
                                else { Text("Отменено") }
                            }.font(.caption)
                        }
                    }.accessibilityIdentifier("schedule.changes")
                }
                if let value = preview {
                    Text("\(value.series) · \(value.stage) · \(value.day) · \(value.zone)")
                    ForEach(value.rows, id: \.id) { row in
                        VStack(alignment: .leading) {
                            Text("\(row.start)–\(row.end) · \(row.title)")
                            Text(([row.venue] + row.roles + row.classes).filter { !$0.isEmpty }.joined(separator: " · "))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if !ScheduleSync.safeDates(stage, value) {
                        Text("Даты различаются. При подтверждении сохранятся ваши даты этапа. Сессии получат даты публикации.")
                    }
                    Button("Применить версию \(value.version) к этапу «\(stage.name)»") { Task { await applyPreview(value) } }.disabled(loading)
                }
            }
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
        .onAppear { visible = true }
        .onDisappear { visible = false; closePreview() }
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

struct ScheduleStatusLink: View {
    let stage: Stage
    @ObservedObject var sync = ScheduleSync.shared
    var body: some View {
        NavigationLink { StageScheduleFilesView(stage: stage) } label: {
            if let warning = stage.publicationWarning { Label(warning, systemImage: "exclamationmark.triangle") }
            else if sync.busy.contains(stage.persistentModelID) {
                ProgressView("Проверяем расписание…")
            } else if let status = sync.status[stage.persistentModelID] {
                Label(status, systemImage: "arrow.triangle.2.circlepath")
            } else if let date = stage.scheduleUpdatedAt {
                Label("Версия от \(date.formatted())", systemImage: "clock.arrow.circlepath")
            } else {
                Text("Официальное расписание")
            }
        }.font(.footnote).accessibilityIdentifier("schedule.status")
    }
}
