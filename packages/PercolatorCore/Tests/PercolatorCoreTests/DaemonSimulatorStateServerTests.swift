import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// `simulator.subscribe`/`simulator.unsubscribe` over a server whose state source is `HeldSimulatorStates` (#290).
@Suite(.timeLimit(.minutes(1))) struct DaemonSimulatorStateServerTests {
    static let session = SessionID(host: HostID(rawValue: "t"), local: "s")
    static let target = SessionTarget(sessionID: session)
    static let fused = SimulatorState(sessionID: session, devices: [], attached: [SimulatorDeviceState(udid: "U", status: .fused)])

    private static func start(_ states: HeldSimulatorStates?) async throws -> (TempDir, DaemonServer) {
        let temp = try TempDir()
        let server = DaemonServer(
            socketPath: temp.url.appending(path: "d.sock"), handler: GatedHandler(), hub: EventHub(), simulatorStates: states,
            streamStopTimeout: .milliseconds(200)
        )
        try await server.start()
        return (temp, server)
    }

    @Test(.timeLimit(.minutes(1)))
    func subscribeAnswersAcceptedPushesTheStateThenChangesUntilUnsubscribed() async throws {
        let states = HeldSimulatorStates()
        await states.setInitial(SimulatorState(sessionID: Self.session, devices: [], attached: []), for: Self.session)
        let (temp, server) = try await Self.start(states)
        defer { temp.remove() }
        defer { await server.stop() }
        var client = try await EnvelopeClient.connect(to: temp.url.appending(path: "d.sock"))
        defer { client.connection.cancel() }
        try await client.send(1, .simulatorSubscribe(Self.target))
        guard case .response(1, .accepted)? = try await client.next() else { Issue.record("expected accepted"); return }
        guard case .simulator(let first)? = try await client.next() else { Issue.record("expected the initial state"); return }
        #expect(first.devices.isEmpty)
        await states.push(Self.fused)
        guard case .simulator(let pushed)? = try await client.next() else { Issue.record("expected a push"); return }
        #expect(pushed == Self.fused)
        try await client.send(2, .simulatorUnsubscribe(Self.target))
        guard case .response(2, .accepted)? = try await client.next() else { Issue.record("expected accepted"); return }
        #expect(await states.unsubscribed.count == 1)
        // Nothing follows the unsubscribe's answer.
        await states.push(Self.fused)
        try await client.send(3, .projectAdd(ProjectAddParams(path: "/p")))
        guard case .response(3, .project(_))? = try await client.next() else { Issue.record("expected no push after the answer"); return }
    }

    /// A second subscribe of the same session gives the first back before it answers; only the new one pushes.
    @Test(.timeLimit(.minutes(1)))
    func aSecondSubscribeReplacesTheFirst() async throws {
        let states = HeldSimulatorStates()
        let (temp, server) = try await Self.start(states)
        defer { temp.remove() }
        defer { await server.stop() }
        var client = try await EnvelopeClient.connect(to: temp.url.appending(path: "d.sock"))
        defer { client.connection.cancel() }
        try await client.send(1, .simulatorSubscribe(Self.target))
        guard case .response(1, .accepted)? = try await client.next() else { Issue.record("expected accepted"); return }
        guard case .simulator? = try await client.next() else { Issue.record("expected the initial state"); return }
        try await client.send(2, .simulatorSubscribe(Self.target))
        guard case .response(2, .accepted)? = try await client.next() else { Issue.record("expected accepted"); return }
        let first = try #require(await states.handedOut.first)
        #expect(await states.unsubscribed == [first])
        guard case .simulator? = try await client.next() else { Issue.record("expected the new initial state"); return }
        #expect(await states.subscribeCount == 2)
        await states.push(Self.fused)
        guard case .simulator(let pushed)? = try await client.next() else { Issue.record("expected one push"); return }
        #expect(pushed == Self.fused)
        try await client.send(3, .projectAdd(ProjectAddParams(path: "/p")))
        guard case .response(3, .project(_))? = try await client.next() else { Issue.record("expected no second push"); return }
    }

    @Test(.timeLimit(.minutes(1)))
    func twoClientsOnOneSessionAreBothPushed() async throws {
        let states = HeldSimulatorStates()
        let (temp, server) = try await Self.start(states)
        defer { temp.remove() }
        defer { await server.stop() }
        var one = try await EnvelopeClient.connect(to: temp.url.appending(path: "d.sock"))
        defer { one.connection.cancel() }
        var two = try await EnvelopeClient.connect(to: temp.url.appending(path: "d.sock"))
        defer { two.connection.cancel() }
        try await one.send(1, .simulatorSubscribe(Self.target))
        try await two.send(1, .simulatorSubscribe(Self.target))
        guard case .response(1, .accepted)? = try await one.next() else { Issue.record("one: expected accepted"); return }
        guard case .simulator? = try await one.next() else { Issue.record("one: expected the initial state"); return }
        guard case .response(1, .accepted)? = try await two.next() else { Issue.record("two: expected accepted"); return }
        guard case .simulator? = try await two.next() else { Issue.record("two: expected the initial state"); return }
        await states.push(Self.fused)
        guard case .simulator(let toOne)? = try await one.next() else { Issue.record("one: expected a push"); return }
        guard case .simulator(let toTwo)? = try await two.next() else { Issue.record("two: expected a push"); return }
        #expect(toOne == Self.fused)
        #expect(toTwo == Self.fused)
    }

    @Test(.timeLimit(.minutes(1)))
    func closingTheConnectionUnsubscribes() async throws {
        let states = HeldSimulatorStates()
        let (temp, server) = try await Self.start(states)
        defer { temp.remove() }
        defer { await server.stop() }
        var client = try await EnvelopeClient.connect(to: temp.url.appending(path: "d.sock"))
        try await client.send(1, .simulatorSubscribe(Self.target))
        guard case .response(1, .accepted)? = try await client.next() else { Issue.record("expected accepted"); return }
        client.connection.cancel()
        #expect(await simulatorStatesEventually { await states.unsubscribed.count == 1 })
    }

    @Test(.timeLimit(.minutes(1)))
    func withoutSimulatorStatesSubscribeIsUnavailable() async throws {
        let (temp, server) = try await Self.start(nil)
        defer { temp.remove() }
        defer { await server.stop() }
        var client = try await EnvelopeClient.connect(to: temp.url.appending(path: "d.sock"))
        defer { client.connection.cancel() }
        try await client.send(1, .simulatorSubscribe(Self.target))
        guard case .response(1, .failure(let error))? = try await client.next() else { Issue.record("expected a failure"); return }
        #expect(error.code == .simulatorUnavailable)
    }
}
