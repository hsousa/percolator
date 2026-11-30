import Foundation
import PercolatorProtocol
import Synchronization
import Testing
@_spi(Testing) import PercolatorStore
@testable import PercolatorCore

private final class Mode: Sendable {
    private let value: Mutex<BrowserPublicSites>
    init(_ mode: BrowserPublicSites) { value = Mutex(mode) }
    var current: BrowserPublicSites { get { value.withLock { $0 } } set { value.withLock { $0 = newValue } } }
}

/// `browser.publicSites` (#962) in the gate.
@Suite(.timeLimit(.minutes(1))) struct BrowserPublicSitesApprovalTests {
    private let session = SessionID(host: HostID(rawValue: "h"), local: "s1")
    private let temp: TempDir
    private let database: DaemonDatabase
    private let clock = ManualClock()
    private let recorder = ApprovalRecorder()
    private let mode = Mode(.allow)

    init() throws {
        temp = try TempDir()
        database = try testDatabase(in: temp.url)
    }

    private func make(_ store: BrowserGrantStore) -> BrowserApprovals {
        let (recorder, mode) = (recorder, mode)
        return BrowserApprovals(
            store: store, publish: { recorder.record($0) }, notify: { recorder.note($0) }, discoveredLoopback: { _ in [] },
            publicSites: { mode.current }, clock: clock)
    }

    private func clean() { temp.remove() }

    private func code(_ approvals: BrowserApprovals, _ target: String, caller: BrowserCaller = .agent) async -> ProtocolError.Code? {
        do {
            try await approvals.authorize(session: session, tab: nil, project: "/p", url: target, caller: caller)
            return nil
        } catch {
            return (error as? ProtocolError)?.code
        }
    }

    /// Whether `target` raises a prompt; the prompt is then left to time out.
    private func asks(_ approvals: BrowserApprovals, _ target: String, caller: BrowserCaller = .agent) async throws -> Bool {
        let before = recorder.requested.count
        let outcome = Outcome()
        let session = session
        let task = Task {
            await outcome.run { try await approvals.authorize(session: session, tab: nil, project: "/p", url: target, caller: caller) }
        }
        defer { task.cancel() }
        while !outcome.finished, recorder.requested.count == before {
            try Task.checkCancellation()
            await Task.yield()
        }
        return recorder.requested.count > before
    }

    @Test(arguments: ["https://example.com/x", "http://93.184.216.34/", "https://www.revolut.com/careers"])
    func allowLetsTheAgentUseAPublicSiteWithoutAPromptOrAGrant(_ target: String) async throws {
        defer { clean() }
        let store = BrowserGrantStore(database: database)
        let approvals = make(store)
        #expect(try await !asks(approvals, target))
        #expect(await code(approvals, target) == nil)
        #expect(await store.grants(project: "/p").isEmpty)
    }

    @Test(arguments: [
        "http://localhost:3000/", "http://127.0.0.1/", "http://[::1]/", "http://192.168.1.1/", "http://10.0.0.2/",
        "http://100.100.1.1/", "https://mac.tail1234.ts.net/", "http://printer.local/", "http://nas/",
    ])
    func allowStillAsksForAPrivateHost(_ target: String) async throws {
        defer { clean() }
        #expect(try await asks(make(BrowserGrantStore(database: database)), target))
    }

    @Test func allowStillAsksAnUnverifiedCaller() async throws {
        defer { clean() }
        #expect(try await asks(make(BrowserGrantStore(database: database)), "https://example.com/", caller: .unverified(UUID())))
    }

    @Test func aSavedDenyStillBinds() async throws {
        defer { clean() }
        let store = BrowserGrantStore(database: database)
        await store.set(project: "/p", site: "example.com", .deny)
        let approvals = make(store)
        #expect(await code(approvals, "https://sub.example.com/") == .siteDenied)
        #expect(recorder.requested.isEmpty)
    }

    @Test func noDatabaseAsksBecauseItsDeniesAreUnknown() async throws {
        defer { clean() }
        #expect(try await asks(make(BrowserGrantStore(database: nil)), "https://example.com/"))
    }

    @Test func unreadableGrantsAskBecauseTheirDeniesAreUnknown() async throws {
        defer { clean() }
        try database.dropTable(.browserGrant)
        #expect(try await asks(make(BrowserGrantStore(database: database)), "https://example.com/"))
    }

    @Test(arguments: [("example.com", #""Deny""#), ("other.com", #""block""#), ("example.com", "deny")])
    func aDroppedEntryOfTheProjectAsksBecauseItMayHaveBeenADeny(site: String, json: String) async throws {
        defer { clean() }
        try seedRow(database, .browserGrant, owner: "/p", id: site, json)
        #expect(try await asks(make(BrowserGrantStore(database: database)), "https://example.com/"))
    }

    @Test func aDroppedEntryOfAnotherProjectDoesNotAsk() async throws {
        defer { clean() }
        try seedRow(database, .browserGrant, owner: "/q", id: "example.com", #""Deny""#)
        #expect(try await !asks(make(BrowserGrantStore(database: database)), "https://example.com/"))
    }

    @Test func theModeIsReadOnEveryCall() async throws {
        defer { clean() }
        let approvals = make(BrowserGrantStore(database: database))
        #expect(try await !asks(approvals, "https://example.com/"))
        mode.current = .ask
        #expect(try await asks(approvals, "https://example.com/"))
        mode.current = .allow
        #expect(try await !asks(approvals, "https://other.com/"))
    }
}
