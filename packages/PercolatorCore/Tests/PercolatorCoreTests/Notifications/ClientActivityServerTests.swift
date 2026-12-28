import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// `client.activity` over a server (#1127): kept per connection by the hello's client kind, dropped when it closes.
@Suite(.timeLimit(.minutes(1))) struct ClientActivityServerTests {
    private static func start(_ gate: AwayGate) async throws -> (TempDir, DaemonServer) {
        let temp = try TempDir()
        let server = DaemonServer(
            socketPath: temp.url.appending(path: "d.sock"), handler: GatedHandler(), hub: EventHub(), activity: gate,
            streamStopTimeout: .milliseconds(200)
        )
        try await server.start()
        return (temp, server)
    }

    private static func gate() -> AwayGate {
        AwayGate(settings: { AwayGate.Settings(awayAfter: .seconds(120), lockCountsAsAway: true) }, clock: ManualClock())
    }

    @Test func aMacReportIsKeptUntilItsConnectionCloses() async throws {
        let gate = Self.gate()
        let (temp, server) = try await Self.start(gate)
        defer { temp.remove() }
        defer { await server.stop() }
        var mac = try await EnvelopeClient.connect(to: temp.url.appending(path: "d.sock"), kind: .mac)
        try await mac.send(1, .clientActivity(ClientActivityParams(state: .active, notificationsAllowed: true)))
        guard case .response(1, .accepted)? = try await mac.next() else { Issue.record("expected accepted"); return }
        #expect(!gate.isAway(for: .waiting))

        mac.connection.cancel()
        #expect(await waitFor { gate.isAway(for: .waiting) })
    }

    /// #1644: page notes sent from the phone are a prompt from it; reading them isn't.
    @Test func notesSentFromThePhoneAreUsingIt() async throws {
        let tab = BrowserTabID(host: HostID(rawValue: "t"), local: "b")
        let (session, simulator) = (SessionID(host: tab.host, local: "s"), SimulatorTabID(host: tab.host, local: "m"))
        for (request, isAway) in [(Request.browserNotesSend(BrowserNoteSendParams(tabID: tab)), true), (.browserNotesList(BrowserTabTarget(tabID: tab)), false),
                                  (.simulatorNotesSend(SimulatorNoteSendParams(sessionID: session, tabID: simulator)), true),
                                  (.simulatorNotesList(SimulatorNotesTarget(sessionID: session, tabID: simulator)), false)] {
            let gate = Self.gate()
            gate.heard(ClientActivityParams(state: .active), kind: .mac, connection: UUID())
            let (temp, server) = try await Self.start(gate)
            defer { temp.remove() }
            defer { await server.stop() }
            var phone = try await EnvelopeClient.connect(to: temp.url.appending(path: "d.sock"), kind: .ios)
            defer { phone.connection.cancel() }
            try await phone.send(1, request)
            _ = try await phone.next()
            #expect(gate.isAway(for: .finished) == isAway, "\(request.method)")
        }
    }

    @Test func aPhoneForegroundOrPromptIsUsingThePhone() async throws {
        let gate = Self.gate()
        gate.heard(ClientActivityParams(state: .active), kind: .mac, connection: UUID())
        let (temp, server) = try await Self.start(gate)
        defer { temp.remove() }
        defer { await server.stop() }
        var phone = try await EnvelopeClient.connect(to: temp.url.appending(path: "d.sock"), kind: .ios)
        defer { phone.connection.cancel() }
        try await phone.send(1, .agentPrompt(AgentPromptParams(agentID: AgentID(host: HostID(rawValue: "t"), local: "a"), text: "hi")))
        _ = try await phone.next()
        #expect(gate.isAway(for: .finished), "a prompt from the phone")

        let again = Self.gate()
        again.heard(ClientActivityParams(state: .active), kind: .mac, connection: UUID())
        let (temp2, server2) = try await Self.start(again)
        defer { temp2.remove() }
        defer { await server2.stop() }
        var phone2 = try await EnvelopeClient.connect(to: temp2.url.appending(path: "d.sock"), kind: .ios)
        defer { phone2.connection.cancel() }
        try await phone2.send(1, .clientActivity(ClientActivityParams(state: .active)))
        guard case .response(1, .accepted)? = try await phone2.next() else { Issue.record("expected accepted"); return }
        #expect(again.isAway(for: .finished), "the phone in the foreground")
    }

    /// #1196: a phone going to the background isn't using it.
    @Test func aPhoneInTheBackgroundIsNotUsingThePhone() async throws {
        let gate = Self.gate()
        gate.heard(ClientActivityParams(state: .active), kind: .mac, connection: UUID())
        let (temp, server) = try await Self.start(gate)
        defer { temp.remove() }
        defer { await server.stop() }
        var phone = try await EnvelopeClient.connect(to: temp.url.appending(path: "d.sock"), kind: .ios)
        defer { phone.connection.cancel() }
        try await phone.send(1, .clientActivity(ClientActivityParams(state: .background)))
        guard case .response(1, .accepted)? = try await phone.next() else { Issue.record("expected accepted"); return }
        #expect(!gate.isAway(for: .finished), "the Mac is in use and the phone isn't")
    }

    @Test func aReportFromAnotherClientKindIsAcceptedAndIgnored() async throws {
        let gate = Self.gate()
        let (temp, server) = try await Self.start(gate)
        defer { temp.remove() }
        defer { await server.stop() }
        var cli = try await EnvelopeClient.connect(to: temp.url.appending(path: "d.sock"))
        defer { cli.connection.cancel() }
        try await cli.send(1, .clientActivity(ClientActivityParams(state: .active)))
        guard case .response(1, .accepted)? = try await cli.next() else { Issue.record("expected accepted"); return }
        #expect(gate.isAway(for: .waiting))
    }
}
