import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorClient

/// #1154: a connection follows a session's two scopes side by side, pushes reach the stream of their scope, and
/// `diff.commit` answers with a summary.
@Suite(.timeLimit(.minutes(1))) struct DaemonClientDiffScopeTests {
    static let session = SessionID(host: HostID(rawValue: "h"), local: "s")
    static let sha = String(repeating: "b", count: 40)

    static func summary(_ revision: UInt64, scope: DiffScope?, path: String) -> DiffSummary {
        DiffSummary(
            sessionID: session, revision: revision, base: "HEAD",
            files: [DiffFileSummary(path: path, status: .modified, additions: 1, deletions: 0, hash: path)], truncated: false, scope: scope
        )
    }

    /// Answers each subscribe with revision 1 of its scope, then pushes revision 2 of both scopes once both are followed.
    /// Records every request it got.
    private static func serve(_ server: LoopbackTransport, requests: Recorded) -> Task<Void, Never> {
        Task {
            var followed = 0
            do {
                for try await frame in server.frames {
                    guard case let .request(id, request)? = try? Envelope(frame: frame) else { continue }
                    await requests.append(request)
                    let response: Response
                    switch request {
                    case .hello:
                        response = .welcome(FakeRemoteDaemon.welcome())
                    case .diffSubscribe(let params) where params.sessionID.local == "refused":
                        response = .failure(ProtocolError(code: .notAGitRepo, message: "plain folder"))
                    case .diffSubscribe(let params) where params.sessionID.local == "odd":
                        response = .accepted
                    case .diffSubscribe(let params) where params.sessionID.local == "early":
                        // A push right behind the subscribe, ahead of its answer: held, then delivered.
                        var early = Self.summary(2, scope: params.scope, path: "early2")
                        early.sessionID = params.sessionID
                        try await server.send(Envelope.diff(early).frame())
                        var first = Self.summary(1, scope: params.scope, path: "early1")
                        first.sessionID = params.sessionID
                        response = .diffSummary(first)
                    case .diffSubscribe(let params):
                        response = .diffSummary(Self.summary(1, scope: params.scope, path: params.scope == nil ? "whole" : "narrow"))
                    case .diffCommit(let params):
                        response = .diffSummary(DiffSummary(
                            sessionID: params.sessionID, revision: 1, base: "p", files: [], truncated: false, commit: params.sha
                        ))
                    default:
                        response = .accepted
                    }
                    try await server.send(Envelope.response(id: id, response).frame())
                    if case .diffSubscribe = request {
                        followed += 1
                        if followed == 2 {
                            try await server.send(Envelope.diff(Self.summary(2, scope: .uncommitted, path: "narrow2")).frame())
                            try await server.send(Envelope.diff(Self.summary(2, scope: nil, path: "whole2")).frame())
                        }
                    }
                }
            } catch {}
        }
    }

    actor Recorded {
        private(set) var requests: [Request] = []
        func append(_ request: Request) { requests.append(request) }
    }

    @Test func eachScopeHasItsOwnStream() async throws {
        let (clientEnd, serverEnd) = LoopbackTransport.pair()
        let recorded = Recorded()
        let server = Self.serve(serverEnd, requests: recorded)
        defer { server.cancel() }
        let (client, _) = try await DaemonClient.connect(transport: clientEnd, clientKind: .test)

        let (whole, wholeEvents) = try await client.subscribe(diff: Self.session)
        let (narrow, narrowEvents) = try await client.subscribe(diff: Self.session, scope: .uncommitted)
        #expect(whole.files.map(\.path) == ["whole"])
        #expect(narrow.files.map(\.path) == ["narrow"])
        var wholeIterator = wholeEvents.makeAsyncIterator()
        var narrowIterator = narrowEvents.makeAsyncIterator()
        #expect(await wholeIterator.next()?.files.map(\.path) == ["whole2"])
        #expect(await narrowIterator.next()?.files.map(\.path) == ["narrow2"])

        // The default scope goes out without one: the same JSON an older client sent.
        try await client.unsubscribe(diff: Self.session, scope: .uncommitted)
        #expect(await narrowIterator.next() == nil)
        let commit = try await client.diffCommit(session: Self.session, sha: Self.sha)
        #expect(commit.commit == Self.sha)

        let sent = await recorded.requests.filter { $0.method.hasPrefix("diff.") }
        #expect(sent == [
            .diffSubscribe(DiffSubscribeParams(sessionID: Self.session)),
            .diffSubscribe(DiffSubscribeParams(sessionID: Self.session, scope: .uncommitted)),
            .diffUnsubscribe(DiffSubscribeParams(sessionID: Self.session, scope: .uncommitted)),
            .diffCommit(DiffCommitParams(sessionID: Self.session, sha: Self.sha)),
        ])
        await client.close()
        #expect(await wholeIterator.next() == nil)
    }

    @Test func fileAndBlobReadsCarryTheirTarget() async throws {
        let (clientEnd, serverEnd) = LoopbackTransport.pair()
        let recorded = Recorded()
        let server = Self.serve(serverEnd, requests: recorded)
        defer { server.cancel() }
        let (client, _) = try await DaemonClient.connect(transport: clientEnd, clientKind: .test)
        _ = try? await client.diffFile(session: Self.session, path: "a", target: .commit(Self.sha))
        _ = try? await client.diffBlob(session: Self.session, path: "a", side: .base, sizeOnly: false, target: .live(.uncommitted))
        _ = try? await client.diffFile(session: Self.session, path: "a")
        let sent = await recorded.requests.filter { $0.method.hasPrefix("diff.") }
        #expect(sent == [
            .diffFile(DiffFileParams(sessionID: Self.session, path: "a", commit: Self.sha)),
            .diffBlob(DiffBlobParams(sessionID: Self.session, path: "a", side: .base, scope: .uncommitted)),
            .diffFile(DiffFileParams(sessionID: Self.session, path: "a")),
        ])
        await client.close()
    }

    @Test func aRefusedOrOddAnswerEndsTheStreamAndAPushAheadOfTheAnswerIsKept() async throws {
        let (clientEnd, serverEnd) = LoopbackTransport.pair()
        let server = Self.serve(serverEnd, requests: Recorded())
        defer { server.cancel() }
        let (client, _) = try await DaemonClient.connect(transport: clientEnd, clientKind: .test)
        let host = HostID(rawValue: "h")

        await #expect(throws: ProtocolError.self) {
            _ = try await client.subscribe(diff: SessionID(host: host, local: "refused"), scope: .uncommitted)
        }
        await #expect(throws: ClientError.unexpectedResponse) {
            _ = try await client.subscribe(diff: SessionID(host: host, local: "odd"))
        }
        // Through the model's protocol, as `DiffSession` follows.
        let connection: any DiffConnection = client
        let (first, events) = try await connection.follow(diff: SessionID(host: host, local: "early"), scope: .uncommitted)
        #expect(first.files.map(\.path) == ["early1"])
        var iterator = events.makeAsyncIterator()
        #expect(await iterator.next()?.files.map(\.path) == ["early2"])

        await client.close()
        await #expect(throws: ClientError.connectionClosed) {
            _ = try await client.subscribe(diff: Self.session, scope: .uncommitted)
        }
    }
}
