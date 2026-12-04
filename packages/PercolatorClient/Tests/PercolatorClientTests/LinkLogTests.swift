import Foundation
@testable import PercolatorClient
import PercolatorProtocol
import Testing

@Suite(.timeLimit(.minutes(1)))
struct LinkLogTests {
    private func project(_ name: String, commands: [ProviderID: Int]?) -> Project {
        var project = Fixtures.project(name)
        project.slashCommands = commands?.mapValues { count in (0..<count).map { "c\($0)" } }
        return project
    }

    @Test func welcomeSummarisesCountsAndEachProjectsSlashCommands() {
        let alpha = project("alpha", commands: [.claude: 120, .codex: 4])
        let beta = project("beta", commands: nil)
        var welcome = Fixtures.welcome(projects: [alpha, beta], sessions: [Fixtures.session("one", in: alpha)], seq: 42, epoch: "e1")
        welcome.daemonVersion = "26.1"
        // One line per project: a host with many projects never makes one line long enough for the log to cut.
        #expect(LinkLog.welcome(welcome) == [
            "welcome protocol \(ProtocolVersion.current) daemon 26.1 seq 42 epoch e1: 2 projects, 1 sessions",
            "welcome project h:p-alpha (alpha) slashCommands claude=120 codex=4",
            "welcome project h:p-beta (beta) slashCommands none",
        ])
    }

    @Test func welcomeWithoutProjectsOrEpoch() {
        #expect(LinkLog.welcome(Fixtures.welcome()) == ["welcome protocol \(ProtocolVersion.current) daemon test seq 0 epoch none: 0 projects, 0 sessions"])
    }

    @Test func upsertOfANewProject() {
        let line = LinkLog.projectChanges(old: nil, new: project("alpha", commands: [.claude: 3]))
        #expect(line == "project h:p-alpha (alpha) added: slashCommands claude=3")
    }

    @Test func upsertNamesEachChangedProviderCount() {
        let old = project("alpha", commands: [.claude: 120, .codex: 4])
        let new = project("alpha", commands: [.claude: 123, "other": 2])
        let line = LinkLog.projectChanges(old: old, new: new)
        #expect(line == "project h:p-alpha upserted: slashCommands[claude] 120 -> 123, slashCommands[codex] 4 -> none, slashCommands[other] none -> 2")
    }

    @Test func upsertNamesARename() {
        let old = project("alpha", commands: nil)
        var new = old
        new.name = "renamed"
        #expect(LinkLog.projectChanges(old: old, new: new) == "project h:p-alpha upserted: name alpha -> renamed")
    }

    @Test func routeKeepsOnlySchemeHostAndPort() throws {
        let url = try #require(URL(string: "wss://user:pw@studio.tail1.ts.net:7443/ws?token=secret#frag"))
        #expect(LinkLog.route(url) == "wss://studio.tail1.ts.net:7443")
        #expect(LinkLog.route(try #require(URL(string: "ws://[fd00::1]:80")))  == "ws://[fd00::1]:80")
        #expect(LinkLog.route(try #require(URL(string: "ws://192.168.1.2")))  == "ws://192.168.1.2")
    }

    private enum Probe: Error { case timedOut(route: String) }

    /// Only a type and a code or case name: an error's description and payload may hold a whole URL (path, query).
    @Test func reasonNamesTheErrorWithoutItsPayload() {
        #expect(LinkLog.reason(Probe.timedOut(route: "ws://a/secret")) == "Probe.timedOut")
        let url = URLError(.timedOut, userInfo: [NSURLErrorFailingURLErrorKey: URL(string: "wss://h:1/ws?token=secret") as Any])
        #expect(LinkLog.reason(url) == "NSURLErrorDomain \(URLError.Code.timedOut.rawValue)")
        let ns = NSError(domain: "NSPOSIXErrorDomain", code: 61, userInfo: [NSLocalizedDescriptionKey: "wss://h:1/ws?token=secret"])
        #expect(LinkLog.reason(ns) == "NSPOSIXErrorDomain 61")
        #expect(LinkLog.reason(POSIXError(.ECONNREFUSED)) == "NSPOSIXErrorDomain \(POSIXErrorCode.ECONNREFUSED.rawValue)")
        #expect(LinkLog.reason(ProtocolError(code: .notFound, message: "wss://secret")) == "ProtocolError notFound")
        #expect(LinkLog.reason(CancellationError()) == "CancellationError")
    }

    @Test func upsertWithoutATrackedChangeStillSaysItArrived() {
        let old = project("alpha", commands: [.claude: 1])
        var new = old
        new.xcode = "27.2"
        #expect(LinkLog.projectChanges(old: old, new: new) == "project h:p-alpha upserted: no name or slash-command change")
    }
}
