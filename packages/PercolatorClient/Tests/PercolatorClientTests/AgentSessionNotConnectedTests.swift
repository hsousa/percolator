import Foundation
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorClient

/// #989: an intent made while the host isn't linked fails at once (no link) or as soon as the link check finds the link
/// silently dead, never waiting on a request that may never be answered.
@MainActor @Suite(.timeLimit(.minutes(1))) struct AgentSessionNotConnectedTests {
    static let agent = AgentID(host: HostID(rawValue: "t"), local: "a")

    /// Counts link checks and whether any was cancelled under it.
    final class LinkChecks: Sendable {
        private let state = Mutex((checks: 0, cancelled: 0))
        var checks: Int { state.withLock { $0.checks } }
        var cancelled: Int { state.withLock { $0.cancelled } }
        func note() { state.withLock { $0.checks += 1 } }
        func noteCancelled() { state.withLock { $0.cancelled += 1 } }
    }

    /// `closesSilentLink`: a check closes the fake's link (failing held requests with `closeError`) once a request is
    /// held, as a check of a dead link does.
    func makeSession(
        _ source: @escaping @MainActor () -> FakeAgentSource?, checks: LinkChecks, closesSilentLink: FakeAgentSource? = nil,
        closeError: any Error = ClientError.connectionClosed
    ) -> AgentSession {
        AgentSession(
            agent: Self.agent, source: source, flushInterval: .zero, backoff: Backoff(initial: .milliseconds(1), maximum: .milliseconds(1)),
            checkLink: {
                checks.note()
                guard let silent = closesSilentLink else { return }
                _ = await waitFor { silent.heldRequests > 0 }
                silent.closeLink(with: closeError)
            })
    }

    @Test func aSendWithNoLinkFailsAtOnceAsNotConnected() async {
        let checks = LinkChecks()
        let session = makeSession({ nil }, checks: checks)
        let sent = await session.send("hi", attachments: [PromptAttachment(number: 1, id: AttachmentID(rawValue: String(repeating: "a", count: 64))!)])
        #expect(!sent)
        #expect(session.failure == NotConnected.text(.message))
        #expect(session.sendNotConnected)
        #expect(session.sending == nil)
        #expect(checks.checks == 0)
    }

    /// The request went out before the link was found dead: it may have landed, and the wording says so.
    @Test func aSendOnASilentLinkFailsOnceTheCheckClosesIt() async {
        let source = FakeAgentSource()
        source.goSilent()
        let checks = LinkChecks()
        let session = makeSession({ source }, checks: checks, closesSilentLink: source)
        let sent = await session.sendTyped("hi", declining: nil)
        #expect(!sent)
        #expect(session.failure == NotConnected.text(.message, lost: true))
        #expect(session.sendNotConnected)
        #expect(session.sending == nil)
        #expect(checks.checks == 1)
        #expect(source.recorded.prompts.isEmpty)
    }

    /// A real silent transport fails its pending requests with its own error (`WebSocketTransportError.silent`), not
    /// `connectionClosed`: still a lost connection.
    @Test func aTransportErrorUnderASendIsALostConnection() async {
        let source = FakeAgentSource()
        source.goSilent()
        let session = makeSession({ source }, checks: LinkChecks(), closesSilentLink: source, closeError: WebSocketTransportError.silent)
        #expect(await session.send("hi") == false)
        #expect(session.failure == NotConnected.text(.message, lost: true))
        #expect(session.sendNotConnected)
    }

    @Test func aSendOnALiveLinkIsCheckedAndGoes() async {
        let source = FakeAgentSource()
        let checks = LinkChecks()
        let session = makeSession({ source }, checks: checks)
        #expect(await session.send("hi"))
        #expect(session.failure == nil)
        #expect(!session.sendNotConnected)
        #expect(source.recorded.prompts == ["hi"])
        #expect(await waitFor { checks.checks == 1 })
    }

    /// The check outlives a quick answer: it may be the one guarding another intent's request (`checkLink` runs one at a
    /// time), so it is never cancelled with its own request.
    @Test func theCheckIsNotCancelledWhenItsRequestAnswers() async {
        let source = FakeAgentSource()
        let checks = LinkChecks()
        let gate = AsyncStream<Void>.makeStream()
        let session = AgentSession(
            agent: Self.agent, source: { source }, flushInterval: .zero,
            checkLink: {
                checks.note()
                for await _ in gate.stream { break }
                if Task.isCancelled { checks.noteCancelled() }
            })
        #expect(await session.send("hi"))
        #expect(await waitFor { checks.checks == 1 })
        gate.continuation.yield()
        gate.continuation.finish()
        #expect(await staysFalse(for: .milliseconds(50)) { checks.cancelled > 0 })
    }

    @Test func theNextSuccessClearsTheNotConnectedFailure() async {
        let source = FakeAgentSource()
        let linked = Mutex(false)
        let checks = LinkChecks()
        let session = makeSession({ linked.withLock { $0 } ? source : nil }, checks: checks)
        #expect(await session.send("hi") == false)
        #expect(session.sendNotConnected)
        // The connection came up after the failure: nothing went on its own; the person's retry sends it once.
        linked.withLock { $0 = true }
        #expect(source.recorded.prompts.isEmpty)
        #expect(await session.send("hi"))
        #expect(session.failure == nil)
        #expect(!session.sendNotConnected)
        #expect(source.recorded.prompts == ["hi"])
    }

    @Test func aRefusalIsNotANotConnectedFailure() async {
        let source = FakeAgentSource()
        source.failSends(with: ProtocolError(code: .invalidRequest, message: "nope"))
        let session = makeSession({ source }, checks: LinkChecks())
        #expect(await session.send("hi") == false)
        #expect(session.failure == "nope")
        #expect(!session.sendNotConnected)
    }

    @Test func aNotConnectedFailureClearsAnEarlierRefusal() async {
        let source = FakeAgentSource()
        source.failSends(with: ProtocolError(code: .invalidRequest, message: "nope"))
        let linked = Mutex(true)
        let session = makeSession({ linked.withLock { $0 } ? source : nil }, checks: LinkChecks())
        await session.interrupt()
        #expect(session.lastSendError?.code == .invalidRequest)
        linked.withLock { $0 = false }
        await session.interrupt()
        #expect(session.lastSendError == nil)
    }

    @Test func theLinkClosedUnderASendIsALostConnection() async {
        // The host removed (its store stopped) mid-send: the client closes and the held request throws.
        let source = FakeAgentSource()
        source.goSilent()
        let session = makeSession({ source }, checks: LinkChecks())
        async let sent = session.send("hi")
        #expect(await waitFor { source.heldRequests == 1 })
        source.closeLink()
        #expect(await sent == false)
        #expect(session.failure == NotConnected.text(.message, lost: true))
        #expect(session.sending == nil)
    }

    @Test func anInterruptOnASilentLinkFailsAsNotConnectedWithNoRetry() async {
        let source = FakeAgentSource()
        source.goSilent()
        let checks = LinkChecks()
        let session = makeSession({ source }, checks: checks, closesSilentLink: source)
        await session.interrupt()
        #expect(session.failure == NotConnected.text(.interrupt, lost: true))
        #expect(!session.sendNotConnected, "Retry resends the composer's text: only for a send")
        #expect(checks.checks == 1)
    }

    @Test func commandsWithNoLinkSayWhatDidntHappen() async {
        let session = makeSession({ nil }, checks: LinkChecks())
        await session.interrupt()
        #expect(session.failure == NotConnected.text(.interrupt))
        #expect(await session.sendNow("q") == false)
        #expect(session.failure == NotConnected.text(.queue))
        await session.cancelQueued("q")
        #expect(session.failure == NotConnected.text(.queue))
        #expect(await session.takeQueued("q") == nil)
        #expect(session.failure == NotConnected.text(.queue))
        #expect(await session.respond(to: "r", decision: .allow) == false)
        #expect(session.failure == NotConnected.text(.answer))
        #expect(!session.sendNotConnected)
    }

    @Test func aQueueActionOnASilentLinkFailsAsNotConnected() async {
        let source = FakeAgentSource()
        source.goSilent()
        let session = makeSession({ source }, checks: LinkChecks(), closesSilentLink: source)
        #expect(await session.sendNow("q") == false)
        #expect(session.failure == NotConnected.text(.queue, lost: true))
    }

    @Test func everyIntentHasBothWordings() {
        let intents: [NotConnected.Intent] = [.message, .interrupt, .queue, .answer, .task]
        for intent in intents {
            #expect(NotConnected.text(intent).hasPrefix("Not connected."))
            #expect(NotConnected.text(intent, lost: true).hasPrefix("Lost the connection."))
        }
        #expect(Set(intents.map { NotConnected.text($0) }).count == intents.count)
    }
}
