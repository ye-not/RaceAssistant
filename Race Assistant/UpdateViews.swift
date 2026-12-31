import SwiftUI
import SwiftData
import ImageIO
import CryptoKit

private struct UpdateImage: View {
    let source: String
    @State private var image: UIImage?
    var body: some View {
        Group {
            if let image { Image(uiImage: image).resizable().scaledToFit().clipShape(.rect(cornerRadius: 14)) }
            else { Color.clear.frame(height: 1) }
        }.task(id: source) {
            guard let url = RaceUpdate.https(source) else { return }
            let name = SHA256.hash(data: Data(source.utf8)).map { String(format: "%02x", $0) }.joined()
            let file = URL.cachesDirectory.appendingPathComponent("ra-update-" + name)
            do {
                let data: Data
                if let saved = try? Data(contentsOf: file) { data = saved }
                else {
                    guard ContentAPI.endpoint("") != nil else { return }
                    data = try await UpdateInbox.download(url, limit: 2_000_000)
                }
                guard let src = CGImageSourceCreateWithData(data as CFData, nil),
                      let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceThumbnailMaxPixelSize: 1024,
                        kCGImageSourceCreateThumbnailWithTransform: true
                      ] as CFDictionary) else { return }
                image = UIImage(cgImage: cg)
                try? data.write(to: file, options: .atomic)
            } catch { image = nil }
        }
    }
}

struct UpdateStrip: View {
    let inbox: UpdateInbox
    let reader: UpdateReader
    @Binding var opened: RaceUpdate?
    @State private var page: String?
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let items = inbox.items(reader, at: .now, banners: true)
            if let first = items.first {
                let index = items.firstIndex { $0.id == page } ?? 0
                TabView(selection: Binding(get: { items[index].id }, set: { page = $0 })) {
                    ForEach(items) { item in
                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                Label(item.type.title, systemImage: item.type.symbol)
                                    .foregroundStyle(.indigo).font(.caption.bold())
                                Spacer()
                                Text("\(index+1) / \(items.count)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                if item.dismissible {
                                    Button { inbox.dismiss(item); Metrics.record(.race_update_dismiss) } label: {
                                        Image(systemName: "xmark.circle.fill").frame(width: 40,height: 40)
                                    }.accessibilityLabel("Скрыть сообщение").foregroundStyle(.secondary)
                                }
                            }.frame(height: 34)
                            Button { opened = item } label: {
                                HStack {
                                    if let source = item.imageURL {
                                        UpdateImage(source: source).frame(maxWidth: 64, maxHeight: 62)
                                    }
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(item.title).font(.headline).lineLimit(2)
                                        Text(item.summary).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.secondary)
                                }.contentShape(Rectangle())
                            }.accessibilityIdentifier("updates.open." + item.id)
                        }.padding(.horizontal, 14).tag(item.id)
                    }
                }.id(first.id).tabViewStyle(.page(indexDisplayMode: .never)).buttonStyle(.plain)
                    .frame(height: 140).background(.indigo.opacity(0.08), in: RoundedRectangle(cornerRadius: 16))
                    .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
            }
        }
    }
}

struct UpdateCenter: View {
    let inbox: UpdateInbox
    let reader: UpdateReader
    var body: some View {
        TimelineView(.everyMinute) { _ in
            let items = inbox.items(reader, at: .now, banners: false)
            List {
                if inbox.refreshFailed {
                    Text("Не удалось обновить сообщения. Проверьте подключение.").font(.footnote)
                }
                ForEach(items) { item in
                    NavigationLink { UpdateDetail(inbox: inbox, item: item, reader: reader) } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Label(item.type.title, systemImage: item.type.symbol)
                                Spacer()
                                if !inbox.read(item) { Text("Новое").bold() }
                            }.font(.caption).foregroundStyle(.indigo)
                            Text(item.title).font(.headline)
                            Text(item.summary).font(.subheadline).foregroundStyle(.secondary)
                            Text(RaceZone.label(item.publishAt, zone: .autoupdatingCurrent, pattern: "d MMMM yyyy")).font(.caption).foregroundStyle(.secondary)
                        }
                    }.swipeActions {
                        if !inbox.read(item) { Button("Прочитано") { inbox.mark([item]) }.tint(.indigo) }
                    }
                }
            }.overlay { if items.isEmpty && !inbox.refreshFailed { ContentUnavailableView("Нет сообщений", systemImage: "tray") } }
                .toolbar { Button("Прочитать все") { inbox.mark(items) }.disabled(items.allSatisfy(inbox.read)) }
                .refreshable { await inbox.refresh() }
        }.navigationTitle("Сообщения")
    }
}

struct UpdateDetail: View {
    let inbox: UpdateInbox
    let item: RaceUpdate
    let reader: UpdateReader
    @Query private var stages: [Stage]
    @Query private var circuits: [Circuit]
    @Query private var series: [Championship]

    var body: some View {
        TimelineView(.everyMinute) { _ in
            if inbox.items(reader, at: .now, banners: false).contains(where: { $0.id == item.id && $0.revision == item.revision }) {
                List {
                    Section {
                        Label(item.type.title, systemImage: item.type.symbol).font(.subheadline.bold()).foregroundStyle(.indigo)
                        Text(item.title).font(.title2.bold())
                        Text(RaceZone.label(item.publishAt, zone: .autoupdatingCurrent, pattern: "d MMMM yyyy")).foregroundStyle(.secondary)
                        if let url = item.imageURL { UpdateImage(source: url) }
                        Text(verbatim: item.body)
                    }.listRowSeparator(.hidden)
                    if Date.now < item.expiresAt, let action = item.action { destination(action) }
                }
            } else { ContentUnavailableView("Сообщение недоступно", systemImage: "tray") }
        }.navigationTitle("Race Updates").navigationBarTitleDisplayMode(.inline)
            .onAppear { inbox.mark([item]); Metrics.record(.race_update_open) }
    }
    @ViewBuilder private func destination(_ action: RaceUpdate.Action) -> some View {
        switch action.kind {
        case .external:
            if let value = action.value, let url = RaceUpdate.https(value) {
                Link("Открыть \(url.host ?? "") ↗", destination: url)
            }
        case .history: NavigationLink("История изменений") { ReleaseHistoryView() }
        case .series:
            let matches = series.filter { $0.name == action.value }
            if matches.count == 1 { NavigationLink(matches[0].name) { ChampionshipDetailView(championship: matches[0]) } }
        case .stage:
            let matches = stages.filter { $0.name == action.value }
            if matches.count == 1 { NavigationLink(matches[0].name) { StageDetailView(stage: matches[0]) } }
        case .circuit:
            let matches = circuits.filter { $0.name == action.value }
            if matches.count == 1 { NavigationLink(matches[0].name) { CircuitDetailView(circuit: matches[0]) } }
        }
    }
}
