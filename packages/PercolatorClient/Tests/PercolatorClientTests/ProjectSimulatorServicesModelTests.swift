import Foundation
import Observation
import PercolatorProtocol
import Testing
@testable import PercolatorClient

/// The project settings' simulator services model (#1323): newest answer wins, the applies line and the first failure.
@MainActor @Suite(.timeLimit(.minutes(1))) struct ProjectSimulatorServicesModelTests {
    /// Requests that wait until the test answers them, in any order.
    @MainActor @Observable final class Pending {
        struct Call {
            let set: [String: Bool]?
            let unset: [String]?
            let reply: CheckedContinuation<SimulatorServicesState, any Error>
        }
        var calls: [Call] = []

        func request(_ set: [String: Bool]?, _ unset: [String]?) async throws -> SimulatorServicesState {
            try await withCheckedThrowingContinuation { calls.append(Call(set: set, unset: unset, reply: $0)) }
        }
    }

    private static func state(_ siri: Bool, pending: Bool = false, changed: [String] = []) -> SimulatorServicesState {
        SimulatorServicesState(
            services: [.init(id: "siri", name: "Siri", effect: "e", running: siri, source: .shared, shared: siri)],
            devices: [.init(udid: "U", name: "iPhone", booted: true, rebootPending: pending)], changed: changed)
    }

    @Test func anOlderAnswerArrivingLastIsDropped() async throws {
        let pending = Pending()
        let model = ProjectSimulatorServicesModel { try await pending.request($0, $1) }
        let read = Task { await model.load() }
        await waitUntil { pending.calls.count == 1 }
        let write = Task { try await model.write(.init(set: ["siri": true])) }
        await waitUntil { pending.calls.count == 2 }
        #expect(pending.calls[1].set == ["siri": true] && pending.calls[1].unset == nil)
        // The write answers first, then the read sent before it.
        pending.calls[1].reply.resume(returning: Self.state(true, pending: true, changed: ["siri"]))
        try await write.value
        pending.calls[0].reply.resume(returning: Self.state(false))
        await read.value
        #expect(model.state == Self.state(true, pending: true, changed: ["siri"]))
        #expect(model.applies == "iPhone restarts with the change once nothing uses it.")
    }

    @Test func aReloadWithNothingPendingClearsTheAppliesLine() async throws {
        let pending = Pending()
        let model = ProjectSimulatorServicesModel { try await pending.request($0, $1) }
        let write = Task { try await model.write(.init(unset: ["siri"])) }
        await waitUntil { pending.calls.count == 1 }
        #expect(pending.calls[0].set == nil && pending.calls[0].unset == ["siri"])
        pending.calls[0].reply.resume(returning: Self.state(false, pending: true, changed: ["siri"]))
        try await write.value
        #expect(model.applies != nil)

        let stillPending = Task { await model.load() }
        await waitUntil { pending.calls.count == 2 }
        pending.calls[1].reply.resume(returning: Self.state(false, pending: true))
        await stillPending.value
        #expect(model.applies != nil)

        let done = Task { await model.load() }
        await waitUntil { pending.calls.count == 3 }
        pending.calls[2].reply.resume(returning: Self.state(false))
        await done.value
        #expect(model.applies == nil)
    }

    @Test func aFailedFirstReadShowsItsErrorAndALaterOneKeepsTheRows() async throws {
        let pending = Pending()
        let model = ProjectSimulatorServicesModel { try await pending.request($0, $1) }
        let refusal = ProtocolError(code: .simulatorUnavailable, message: "Simulators aren't available")
        let first = Task { await model.load() }
        await waitUntil { pending.calls.count == 1 }
        pending.calls[0].reply.resume(throwing: refusal)
        await first.value
        #expect((model.failure as? ProtocolError) == refusal && model.state == nil)

        let second = Task { await model.load() }
        await waitUntil { pending.calls.count == 2 }
        pending.calls[1].reply.resume(returning: Self.state(true))
        await second.value
        #expect(model.failure == nil && model.state == Self.state(true))

        let third = Task { await model.load() }
        await waitUntil { pending.calls.count == 3 }
        pending.calls[2].reply.resume(throwing: refusal)
        await third.value
        #expect(model.failure == nil && model.state == Self.state(true))

        // A refused write throws for the alert and leaves what is shown.
        let write = Task { try await model.write(.init(set: ["siri": false])) }
        await waitUntil { pending.calls.count == 4 }
        pending.calls[3].reply.resume(throwing: refusal)
        await #expect(throws: ProtocolError.self) { try await write.value }
        #expect(model.state == Self.state(true))
    }
}
