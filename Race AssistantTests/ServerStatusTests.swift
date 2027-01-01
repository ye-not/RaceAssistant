import Foundation
import SwiftData
import Testing
@testable import Race_Assistant

private final class IndexResponse: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "127.0.0.1" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let cached = request.value(forHTTPHeaderField: "If-None-Match") == "v1"
        let status = cached ? 304 : 200
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
                                       headerFields: ["ETag": "v1"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !cached { client?.urlProtocol(self, didLoad: Data(#"{"schemaVersion":2,"items":[]}"#.utf8)) }
        client?.urlProtocolDidFinishLoading(self)
    }
}

@MainActor struct ServerStatusTests {
    @Test func reportSurvivesFailureAndRestart() throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let report = ServerStatus(defaults: defaults)
        #expect(report.title(enabled: false) == "Синхронизация отключена")
        #expect(report.title(enabled: true) == "Подключение ещё не проверялось")
        report.begin(.links)
        #expect(report.title(enabled: true) == "Выполняется обновление")
        let first = Date(timeIntervalSince1970: 12345)
        report.changed(now: first)
        report.finish(.links, error: nil, now: first)
        report.begin(.schedules)
        report.finish(.schedules, error: "offline")
        report.finish(.links, error: nil)
        let reopened = ServerStatus(defaults: defaults)
        #expect(reopened.error == "offline")
        #expect(reopened.checked == first && reopened.updated == first)
        reopened.finish(.schedules, error: nil, cancelled: true)
        #expect(reopened.error == "offline")
        reopened.finish(.schedules, error: nil)
        #expect(reopened.title(enabled: true) == "Последняя проверка успешна")
        #expect(reopened.checked != first && reopened.updated == first)
    }

    @Test func conditionalIndexAndOfflineRetry() async throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let report = ServerStatus(defaults: defaults)
        let sync = ScheduleSync(defaults: defaults, report: report)
        let model = try ModelContainer(for: AppModelContainer.schema, configurations: [ModelConfiguration(isStoredInMemoryOnly: true)])
        let url = URL(string: "http://127.0.0.1:1")!
        for kind in [IndexResponse.self, OfflineScheduleProtocol.self, IndexResponse.self] as [URLProtocol.Type] {
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [kind]
            let session = URLSession(configuration: config)
            defer { session.invalidateAndCancel() }
            let previous = report.checked
            await sync.discover(model.mainContext, base: url, session: session)
            if kind == OfflineScheduleProtocol.self {
                #expect(report.error != nil && report.checked == previous)
            } else {
                #expect(report.error == nil && report.checked != previous)
            }
            #expect(report.updated == nil && !report.busy)
        }
    }
}
