import CryptoKit
import Foundation
import SwiftData
import Testing
@testable import Race_Assistant

@Suite(.serialized) @MainActor struct ContentTests {
    private func memory() throws -> ModelContainer {
        let schema = AppModelContainer.schema
        return try ModelContainer(for: schema, configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)])
    }

    @Test func combinations() {
        let order: [LinkPair.Level] = [.stage, .series, .circuit]
        for timing in 0..<8 {
            for stream in 0..<8 {
                func address(_ mask: Int, _ i: Int) -> String? {
                    mask & (1 << i) == 0 ? nil : "https://example.org/\(i)"
                }
                let levels = order.enumerated().map { i, level in
                    (level, LinkPair(timing: address(timing, i), stream: address(stream, i)))
                }
                #expect(LinkPair.resolve(levels, \.timing)?.1 == order.indices.first(where: { address(timing, $0) != nil }).map { order[$0] })
                #expect(LinkPair.resolve(levels, \.stream)?.1 == order.indices.first(where: { address(stream, $0) != nil }).map { order[$0] })
            }
        }
        for bad in ["javascript:x", "https://", "https://u@example.org", "https://example.org:90000", "bad"] {
            let levels: [(LinkPair.Level,LinkPair)] = [(.stage,.init(timing: bad, stream: nil)),
                                                       (.circuit,.init(timing: "https://example.org", stream: nil))]
            #expect(LinkPair.resolve(levels, \.timing)?.1 == .circuit)
        }
    }

    private func feed(_ revision: Int, _ value: String = "null") -> Data {
        Data("""
        {"schemaVersion":1,"complete":true,"count":1,"links":[{"id":"stage:test-bahrain","revision":\(revision),"timing":\(value),"stream":null}]}
        """.utf8)
    }

    @Test func cacheAndBackup() throws {
        let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
        let content = OfficialContent(defaults: defaults)
        let first = feed(2, #""https://example.org/t""#)
        #expect(content.apply(first))
        #expect(content.apply(first))
        let raw = String(decoding: first, as: UTF8.self)
        for invalid in [feed(1), feed(2), feed(3, #""file:///fixture""#), Data(first.dropLast()),
                        Data(raw.replacingOccurrences(of: ",\"stream\":null", with: "").utf8),
                        Data(raw.replacingOccurrences(of: "true", with: "false").utf8),
                        Data(#"{"schemaVersion":1,"complete":true,"count":0,"links":[]}"#.utf8)] {
            #expect(!content.apply(invalid))
        }
        #expect(defaults.data(forKey: OfficialContent.key) == first)
        let store = try memory()
        let series = Championship(name: "Formula 1")
        let season = Season(year: 2027, championship: series)
        let stage = Stage(name: "Test", startDate: .now, endDate: .now, season: season)
        stage.eventKind = .test
        stage.testingID = "bahrain"
        stage.personalLinks = "https://example.org/private"
        store.mainContext.insert(stage)
        try store.mainContext.save()
        try ContentIndex.bind(store.mainContext)
        #expect(stage.contentID == "stage:test-bahrain")
        #expect(series.contentID != nil)
        series.name = "Renamed"
        try store.mainContext.save()
        try ContentIndex.bind(store.mainContext)
        #expect(LinkPair.resolve(content.levels(stage), \.timing)?.1 == .stage)
        #expect(LinkPair.resolve(content.levels(stage), \.stream)?.1 == .series)
        let inbox = UpdateInbox(defaults: defaults)
        inbox.replace(.sample(now: .now))
        var copy = try PortableBackup.capture(store.mainContext, defaults: defaults)
        let restored = try PortableBackup.decode(copy.verifiedFile())
        let other = try memory()
        try restored.populate(other.mainContext)
        let saved = try #require(other.mainContext.fetch(FetchDescriptor<Stage>()).first)
        #expect(saved.personalLinks == stage.personalLinks && saved.contentID == stage.contentID)
        #expect(saved.season?.championship?.contentID == series.contentID)
        #expect(content.apply(feed(3)))
        #expect(LinkPair.resolve(content.levels(saved), \.timing)?.1 == .series)
        restored.preferences.apply(defaults)
        #expect(OfficialContent(defaults: defaults).pair(saved.contentID).timing == "https://example.org/t")
        for kind in ["Championship","Stage","Circuit"] { copy.columns.removeValue(forKey: kind + ".contentID") }
        let body = try PropertyListEncoder().encode(copy)
        let legacy = Data("RaceAssistant/4\n".utf8) + Data(SHA256.hash(data: body)) + body
        let target = try memory()
        try PortableBackup.decode(legacy).populate(target.mainContext)
        let old = try #require(target.mainContext.fetch(FetchDescriptor<Stage>()).first)
        #expect(old.contentID == nil && old.personalLinks == stage.personalLinks && old.isTesting)
    }

    @Test func unavailableServer() async throws {
        let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
        let cache = OfficialContent(defaults: defaults)
        let old = feed(2, #""https://example.org/t""#)
        #expect(cache.apply(old))
        setenv("RA_LOCAL_CONTENT", "http://127.0.0.1:1", 1)
        defer { unsetenv("RA_LOCAL_CONTENT") }
        let inbox = UpdateInbox(defaults: defaults)
        inbox.replace(.sample(now: .now))
        let previous = defaults.data(forKey: "updates.v1")
        await cache.refresh()
        await inbox.refresh()
        #expect(previous != nil && previous == defaults.data(forKey: "updates.v1"))
        #expect(defaults.data(forKey: OfficialContent.key) == old)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["RA_PROBE"] != nil))
    func localEditor() async throws {
        setenv("RA_LOCAL_CONTENT", "http://127.0.0.1:55718", 1)
        defer { unsetenv("RA_LOCAL_CONTENT") }
        let defaults = try #require(UserDefaults(suiteName: UUID().uuidString))
        let links = OfficialContent(defaults: defaults)
        let inbox = UpdateInbox(defaults: defaults)
        let series = Championship(name: "Formula 1")
        series.contentID = ContentIndex.entries.first { $0.name == series.name }?.id
        let season = Season(year: 2027, championship: series)
        let stage = Stage(name: "Test", startDate: .now, endDate: .now, season: season)
        stage.contentID = "stage:test-bahrain"
        for revision in 2...4 {
            await links.refresh()
            await inbox.refresh()
            let visible = inbox.items(UpdateReader(), at: .now, banners: true)
            let timing = LinkPair.resolve(links.levels(stage), \.timing)
            if revision == 4 {
                #expect(timing?.1 == .series)
                #expect(inbox.items(UpdateReader(), at: .now, banners: false).isEmpty)
                #expect(defaults.data(forKey: OfficialContent.key) != nil)
            } else {
                #expect(timing?.0.absoluteString == "https://example.org/\(revision)")
                let message = try #require(visible.first)
                #expect(message.revision == revision)
                inbox.mark([message])
                #expect(inbox.items(UpdateReader(), at: .now, banners: true).isEmpty)
            }
        }
    }
}
