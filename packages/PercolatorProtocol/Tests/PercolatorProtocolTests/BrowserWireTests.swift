import Foundation
import Testing
@testable import PercolatorProtocol

@Suite(.timeLimit(.minutes(1))) struct BrowserWireTests {
    static let host = HostID(rawValue: "h")
    static let tab = BrowserTabID(host: host, local: "b")
    static let sessionID = SessionID(host: host, local: "s")

    private func roundTrip<T: Codable>(_ value: T) throws -> T {
        try PercolatorJSON.decoder().decode(T.self, from: PercolatorJSON.encoder().encode(value))
    }

    private func object(_ value: some Encodable) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])
    }

    private func session(tabs: [BrowserTab]? = nil, layout: SessionLayout? = nil) -> Session {
        Session(
            id: Self.sessionID, projectID: ProjectID(host: Self.host, local: "p"), name: "n", workspace: .root, status: .idle,
            agents: [], createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0),
            layout: layout, browserTabs: tabs
        )
    }

    @Test func aBrowserSurfaceEncodesItsKindAndTabID() throws {
        let json = try object(Surface.browser(Self.tab))
        #expect(json["kind"] as? String == "browser")
        #expect(json["id"] as? String == "h:b")
        #expect(json.count == 2)
        #expect(try roundTrip(Surface.browser(Self.tab)) == .browser(Self.tab))
        #expect(Surface.browser(Self.tab).id == "browser:h:b")
    }

    @Test func anOlderPeersUnknownBrowserSurfaceComesBackAsTheSameTab() throws {
        // A 45 peer decodes the tab as `.unknown` and writes it back unchanged with its next layout op.
        let older = Surface.unknown(kind: "browser", id: "h:b", extra: [:])
        let data = try PercolatorJSON.encoder().encode(older)
        #expect(try PercolatorJSON.decoder().decode(Surface.self, from: data) == .browser(Self.tab))
    }

    @Test func aBrowserSurfaceWithAMalformedIDIsKeptAsUnknown() throws {
        let data = Data(#"{"kind":"browser","id":"nohost"}"#.utf8)
        #expect(try PercolatorJSON.decoder().decode(Surface.self, from: data) == .unknown(kind: "browser", id: "nohost", extra: [:]))
    }

    @Test func aSessionWithoutBrowserTabsDecodesAsNilAndOmitsTheKey() throws {
        let plain = session()
        #expect(try object(plain)["browserTabs"] == nil)
        #expect(try roundTrip(plain).browserTabs == nil)
    }

    @Test func aSessionsBrowserTabsRoundTrip() throws {
        let tabs = [
            BrowserTab(id: Self.tab, url: "http://localhost:5173/", title: "Vite"),
            BrowserTab(id: BrowserTabID(host: Self.host, local: "c"), url: ""),
        ]
        #expect(try roundTrip(session(tabs: tabs)).browserTabs == tabs)
    }

    @Test func aMalformedBrowserTabListDecodesAsNilWithoutLosingTheSession() throws {
        var json = try object(session())
        json["browserTabs"] = [["id": "nohost", "url": 3]]
        let data = try JSONSerialization.data(withJSONObject: json)
        let decoded = try PercolatorJSON.decoder().decode(Session.self, from: data)
        #expect(decoded.browserTabs == nil)
        #expect(decoded.name == "n")
    }

    @Test func reconcilingDropsTheSurfaceOfARemovedTab() {
        let kept = BrowserTabID(host: Self.host, local: "c")
        let layout = SessionLayout(side: [.browser(Self.tab), .browser(kept)])
        let old = session(tabs: [BrowserTab(id: Self.tab, url: ""), BrowserTab(id: kept, url: "")], layout: layout)
        let new = session(tabs: [BrowserTab(id: kept, url: "")], layout: layout)
        #expect(layout.reconciled(from: old, to: new).side == [.browser(kept)])
    }

    @Test func theRequestsAndResultRoundTripWithTheirNames() throws {
        let open = Request.browserOpen(BrowserOpenParams(sessionID: Self.sessionID, url: "http://localhost:5173", region: .main))
        let update = Request.browserNavigate(BrowserNavigateParams(tabID: Self.tab, url: "http://localhost:5173/docs"))
        #expect(open.method == "browser.open")
        #expect(update.method == "browser.navigate")
        for request in [open, update] {
            let envelope = Envelope.request(id: 3, request)
            #expect(try roundTrip(envelope) == envelope)
        }
        let answer = Envelope.response(id: 3, .browserTab(Self.tab))
        #expect(try roundTrip(answer) == answer)
    }

    @Test func openWithAPathEncodesItAndRoundTrips() throws {
        let params = BrowserOpenParams(sessionID: Self.sessionID, url: "", path: "site/index.html")
        let json = String(decoding: try PercolatorJSON.encoder().encode(params), as: UTF8.self)
        #expect(json.contains(#""path":"site/index.html""#))
        #expect(try roundTrip(params) == params)
    }

    @Test func openWithoutAPathOmitsItAndAV127PayloadDecodesNil() throws {
        let json = String(decoding: try PercolatorJSON.encoder().encode(BrowserOpenParams(sessionID: Self.sessionID, url: "")), as: UTF8.self)
        #expect(!json.contains("path"))
        let old = Data(#"{"region":"side","sessionID":"h:s","url":"http://localhost:5173"}"#.utf8)
        let params = try PercolatorJSON.decoder().decode(BrowserOpenParams.self, from: old)
        #expect(params.path == nil)
        #expect(params.url == "http://localhost:5173")
    }

    @Test func navigateWithAPathEncodesItAndRoundTrips() throws {
        let params = BrowserNavigateParams(tabID: Self.tab, url: "", path: "~/site/index.html")
        let json = String(decoding: try PercolatorJSON.encoder().encode(params), as: UTF8.self)
        #expect(json.contains(#""path":"~/site/index.html""#))
        #expect(try roundTrip(params) == params)
    }

    @Test func navigateWithoutAPathOmitsItAndAV133PayloadDecodesNil() throws {
        let json = String(decoding: try PercolatorJSON.encoder().encode(BrowserNavigateParams(tabID: Self.tab, url: "https://a.dev")), as: UTF8.self)
        #expect(!json.contains("path"))
        let old = Data(#"{"tabID":"h:b","url":"https://a.dev"}"#.utf8)
        let params = try PercolatorJSON.decoder().decode(BrowserNavigateParams.self, from: old)
        #expect(params.path == nil)
        #expect(params.url == "https://a.dev")
    }

    @Test func openWithoutARegionDecodesNil() throws {
        let data = Data(#"{"sessionID":"h:s","url":""}"#.utf8)
        let params = try PercolatorJSON.decoder().decode(BrowserOpenParams.self, from: data)
        #expect(params.region == nil)
        #expect(params.url.isEmpty)
    }
}
