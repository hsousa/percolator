import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct LinkTraceTests {
    private static let host = HostID(rawValue: "h")

    private static func project(_ local: String, commands: [ProviderID: [String]]?) -> Project {
        Project(id: ProjectID(host: host, local: local), name: local, path: "/\(local)", isGitRepository: true, slashCommands: commands)
    }

    /// Counts per project and provider, never a name or path; projects and providers sorted.
    @Test func theWelcomeSummaryCountsProjectsSessionsAndCommands() {
        let snapshot = Snapshot(projects: [
            Self.project("p2", commands: nil),
            Self.project("p1", commands: ["codex": ["a"], "claude": ["x", "y", "z"]]),
            Self.project("p3", commands: [:]),
        ], sessions: [])
        let welcome = Welcome(
            protocolVersion: 1, daemonVersion: "d", hostID: Self.host, snapshot: snapshot, seq: 12, epoch: "ABCDEF0123456789"
        )
        #expect(LinkTrace.summary(welcome)
            == "welcome seq 12 epoch abcdef01: 3 projects, 0 sessions; slash commands h:p1 claude 3 codex 1, h:p2 none, h:p3 none")
    }

    /// The first reason wins (whoever cancels records first); the close is logged once, with the fallback only when none was.
    @Test func theFirstCloseReasonWinsAndTheCloseIsLoggedOnce() {
        let lines = LinkLines()
        let trace = LinkTrace(connection: UUID(), kind: .remote(source: "10.0.0.2"), peer: nil, sink: lines.sink)
        trace.mark(.daemonStopping)
        trace.mark(.peerClosed)
        trace.closed(otherwise: .peerClosed)
        trace.closed(otherwise: .eventOverflow)
        #expect(lines.all == ["\(trace.label) [remote]: closed: daemon stopping"])
    }

    /// Admission names the paired device (sanitized name); a non-welcome answer says why.
    @Test func admissionNamesTheDeviceAndRefusalsSayWhy() {
        let lines = LinkLines()
        let trace = LinkTrace(connection: UUID(), kind: .remote(source: "10.0.0.2"), peer: nil, sink: lines.sink)
        trace.admitted(Device(id: "d1", name: "Phone\u{202E}", publicKey: "", addedAt: Date(timeIntervalSince1970: 0)))
        trace.hello(Hello(protocolVersion: 170, clientKind: .ios, minimumPeer: 160))
        trace.answered(.failure(ProtocolError(code: .versionMismatch, message: "x")))
        trace.answered(.accepted)
        let peer = "\(trace.label) [device d1 \"Phone\" ios v170]"
        #expect(lines.all == [
            "\(trace.label) [device d1 \"Phone\"]: admitted",
            "\(peer): hello (accepts 160+)",
            "\(peer): hello refused: versionMismatch",
            "\(peer): hello answered without a welcome",
        ])
    }

    @Test func everyCloseReasonReadsAsText() {
        let ends: [LinkTrace.End] = [
            .peerClosed, .eventOverflow, .eventSendFailed, .protocolError(.invalidRequest), .transportError("silent"),
            .closedByDaemon, .helloTimeout, .daemonStopping, .deviceRevoked, .remoteAccessOff, .remoteReconfigured,
            .backgroundLimit, .toolRevoked,
        ]
        #expect(Set(ends.map(\.text)).count == ends.count)
        #expect(LinkTrace.End.transportError("silent").text == "transport error: silent")
    }
}

private enum LinkFailure: Error {
    case silent
    case refused(String)
}

@Suite(.timeLimit(.minutes(1))) struct LinkEndTests {
    /// A transport error is logged by type and case (or code), never its message or payload.
    @Test func aThrownErrorReadsAsItsCaseOrCode() {
        #expect(DaemonServer.end(for: LinkFailure.silent) == .transportError("LinkFailure.silent"))
        #expect(DaemonServer.end(for: LinkFailure.refused("secret")) == .transportError("LinkFailure.refused"))
        #expect(DaemonServer.end(for: POSIXError(.EPIPE)) == .transportError("NSPOSIXErrorDomain 32"))
        #expect(DaemonServer.end(for: ProtocolError(code: .notPaired, message: "x")) == .protocolError(.notPaired))
    }

    /// A cancel through the traced side records its reason first; everything else reaches the base transport.
    @Test func aTracedCancelRecordsItsReasonAndTheRestForwards() async throws {
        let lines = LinkLines()
        let trace = LinkTrace(connection: UUID(), kind: .local, peer: nil, sink: lines.sink)
        let (client, served) = LoopbackTransport.pair()
        let traced = TracedTransport(served, trace: trace, end: .helloTimeout)
        try await traced.start()
        #expect(served.startCount == 1)
        #expect(traced.maxPayloadLength == served.maxPayloadLength)
        #expect(await traced.checkAlive() == (await served.checkAlive()))
        traced.tolerateSilence(true)
        #expect(served.toleratesSilence)
        var received = client.frames.makeAsyncIterator()
        try await traced.send(Frame(kind: .control, payload: Data("x".utf8)))
        #expect(try await received.next() != nil)
        var frames = traced.frames.makeAsyncIterator()
        try await client.send(Frame(kind: .control, payload: Data("y".utf8)))
        #expect(try await frames.next() != nil)

        traced.cancel()
        #expect(served.cancelCount >= 1)
        trace.closed(otherwise: .peerClosed)
        #expect(lines.last == "\(trace.label) [local]: closed: no hello in time")
    }
}

@Suite(.timeLimit(.minutes(1))) struct ProjectUpsertLogTests {
    private static let base = Project(
        id: ProjectID(host: HostID(rawValue: "h"), local: "p"), name: "p", path: "/secret/p", isGitRepository: true,
        slashCommands: ["claude": ["a", "b"]]
    )

    @Test func aNewProjectIsAdded() {
        #expect(ProjectUpsertLog.line(from: nil, to: Self.base) == "project.upserted h:p: added")
    }

    /// Slash commands as per-provider counts; other fields by name only, never their values.
    @Test func changedFieldsAreNamedAndSlashCommandsCounted() {
        var new = Self.base
        new.slashCommands = ["claude": ["a", "b", "c"], "codex": ["x"]]
        new.path = "/elsewhere"
        new.xcode = "27.2"
        let line = ProjectUpsertLog.line(from: Self.base, to: new)
        #expect(line == "project.upserted h:p: path, slashCommands[claude] 2 -> 3, slashCommands[codex] none -> 1, xcode")
        #expect(!line.contains("elsewhere") && !line.contains("27.2"))
    }

    @Test func sameCountDifferentNamesAndRemovalsShow() {
        var renamed = Self.base
        renamed.slashCommands = ["claude": ["a", "z"]]
        #expect(ProjectUpsertLog.changes(from: Self.base, to: renamed) == ["slashCommands[claude] 2 -> 2 (names changed)"])
        var cleared = Self.base
        cleared.slashCommands = nil
        #expect(ProjectUpsertLog.changes(from: Self.base, to: cleared) == ["slashCommands[claude] 2 -> none"])
    }

    @Test func anUnchangedProjectSaysSo() {
        #expect(ProjectUpsertLog.line(from: Self.base, to: Self.base) == "project.upserted h:p: no field changed")
    }

    /// Live fields (`settings`, `worktreePool`) are fields like any other.
    @Test func liveFieldsAreNamed() {
        var new = Self.base
        new.worktreePool = WorktreePoolCounts(free: 1, held: 0)
        #expect(ProjectUpsertLog.changes(from: Self.base, to: new) == ["worktreePool"])
    }
}
