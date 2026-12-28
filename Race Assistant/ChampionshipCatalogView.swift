import SwiftUI
import SwiftData
import UniformTypeIdentifiers
import UIKit

struct ChampionshipCatalogView: View {
    @Query(sort: \Championship.name) private var championships: [Championship]
    @State private var selected: Championship?
    @State private var adding = false
    var body: some View {
        TimelineView(.everyMinute) { clock in
            ExplorerList(series: true, items: championships.map { ExplorerItem($0, now: clock.date) }) { object in
                if case .series(let series) = object, selected == nil { selected = series }
            }
        }
        .navigationDestination(item: $selected) { ChampionshipDetailView(championship: $0) }
        .navigationTitle("Гоночные серии")
        .toolbar { Button { adding = true } label: { Image(systemName: "plus") } }
        .sheet(isPresented: $adding) { AddChampionshipView { selected = $0 } }
    }
}

struct ChampionshipBrandView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    let championship: Championship
    @State private var data: Data?
    @State private var website: String
    @State private var importing = false
    @State private var error: String?
    init(championship: Championship) {
        self.championship = championship
        _data = State(initialValue: championship.logoData)
        _website = State(initialValue: championship.website)
    }
    var body: some View {
        Form {
            Section("Серия") {
                CatalogLogo(data: data, symbol: "flag.checkered").frame(height: 90)
                Button("Загрузить логотип PNG / JPEG") { importing = true }
                if data != nil { Button("Удалить логотип", role: .destructive) { data = nil } }
                TextField("Сайт (необязательно)", text: $website).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
            }
        }
        .navigationTitle("Логотип и сайт")
        .toolbar { Button("Сохранить") {
            let site = website.trimmingCharacters(in: .whitespacesAndNewlines)
            guard site.isEmpty || (URL(string: site)?.host != nil && ["https", "http"].contains(URL(string: site)?.scheme ?? "")) else { error = "Укажите адрес https:// или http://"; return }
            championship.logoData = data; championship.website = site
            do { try modelContext.save(); dismiss() } catch { modelContext.rollback(); self.error = error.localizedDescription }
        } }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.png, .jpeg]) { result in
            do {
                let url = try result.get(), access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                let bytes = try Data(contentsOf: url)
                guard bytes.count <= 5 * 1024 * 1024, let image = UIImage(data: bytes) else { throw CircuitSchemeRenderer.RenderError.invalid }
                data = image.pngData()
            } catch { self.error = error.localizedDescription }
        }
        .alert("Ошибка", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK") { error = nil }
        } message: { Text(error ?? "") }
    }
}
