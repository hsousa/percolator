import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// `sessions.autoName.model` as an ordered list: each model tried through the daemon's routing (`apple` on device,
/// the rest the one-shot) until one names the session.
extension SessionNamerTests {
    private static let appleThenHaiku = #"{"sessions": {"autoName": {"model": ["apple", "haiku"]}}}"#
    private static let onDeviceName = GeneratedName(title: "Fix Keychain Crash", branch: "fix-keychain-crash")

    @Test(.timeLimit(.minutes(1)))
    func anUnavailableOnDeviceModelFallsToTheNextModel() async throws {
        let onDevice = OnDeviceNameGenerator(model: FakeOnDeviceModel(available: false, .answer(OnDeviceNameAnswer(title: "x", branch: "x"))))
        let r = try await Rig(localConfig: Self.appleThenHaiku, onDevice: onDevice)
        defer { r.f.temp.remove() }
        let session = try await r.pendingSession()
        await r.namer.start(session: session.id, prompt: "fix it", match: nil, renameBranch: true)
        await r.namer.waitForIdle()
        #expect(await r.generator.calls == [StubGenerator.Call(task: "fix it", instructions: nil, model: "haiku", account: nil)])
        #expect(try await r.stored(session.id).name == "Fix It")
    }

    @Test(.timeLimit(.minutes(1)))
    func anOnDeviceAnswerNeverAsksTheOneShot() async throws {
        let onDevice = StubGenerator(reply: Self.onDeviceName)
        let r = try await Rig(localConfig: Self.appleThenHaiku, onDevice: onDevice)
        defer { r.f.temp.remove() }
        let session = try await r.pendingSession()
        await r.namer.start(session: session.id, prompt: "fix the keychain crash", match: nil, renameBranch: true)
        await r.namer.waitForIdle()
        #expect(await onDevice.calls.map(\.model) == ["apple"])
        #expect(await r.generator.calls.isEmpty)
        let stored = try await r.stored(session.id)
        #expect(stored.name == "Fix Keychain Crash")
        guard case let .worktree(_, branch, _, _) = stored.workspace else { Issue.record("expected a worktree"); return }
        #expect(branch == "fix-keychain-crash")
    }

    @Test(.timeLimit(.minutes(1)))
    func noModelAnsweringKeepsThePlaceholder() async throws {
        let onDevice = StubGenerator(reply: nil)
        let r = try await Rig(reply: nil, localConfig: Self.appleThenHaiku, onDevice: onDevice)
        defer { r.f.temp.remove() }
        let session = try await r.pendingSession()
        await r.namer.start(session: session.id, prompt: "fix it", match: nil, renameBranch: true)
        await r.namer.waitForIdle()
        #expect(await onDevice.calls.count == 1)
        #expect(await r.generator.calls.map(\.model) == ["haiku"])
        let stored = try await r.stored(session.id)
        #expect(stored.name == "placeholder" && stored.namePending == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func theDefaultAsksTheOnDeviceModelThenTheProvidersCheapest() async throws {
        let onDevice = StubGenerator(reply: nil)
        let r = try await Rig(onDevice: onDevice)
        defer { r.f.temp.remove() }
        let session = try await r.pendingSession()
        await r.namer.start(session: session.id, prompt: "fix it", match: nil, renameBranch: true)
        await r.namer.waitForIdle()
        #expect(await onDevice.calls.map(\.model) == ["apple"])
        #expect(await r.generator.calls.map(\.model) == ["cheapest"])
        #expect(try await r.stored(session.id).name == "Fix It")
    }

    @Test(.timeLimit(.minutes(1)))
    func cancellingStopsTheModelList() async throws {
        let onDevice = StubGenerator(reply: Self.onDeviceName, gated: true)
        let r = try await Rig(localConfig: Self.appleThenHaiku, onDevice: onDevice)
        defer { r.f.temp.remove() }
        let session = try await r.pendingSession()
        await r.namer.start(session: session.id, prompt: "fix it", match: nil, renameBranch: true)
        await onDevice.waitForCalls()
        // Through the protocol, as the manager calls it: called on the concrete actor, `cancel` resolves to the no-op default.
        await (r.namer as any SessionNaming).cancel(session: session.id)
        await r.namer.waitForIdle()
        #expect(await onDevice.cancelled)
        #expect(await r.generator.calls.isEmpty)
        let stored = try await r.stored(session.id)
        #expect(stored.name == "placeholder" && stored.namePending == nil)
    }

    /// A limit stops only the account's one-shot: the on-device model needs no account.
    @Test(.timeLimit(.minutes(1)))
    func aLimitedAgentStillNamesOnDevice() async throws {
        let onDevice = StubGenerator(reply: nil)
        let r = try await Rig(localConfig: Self.appleThenHaiku, onDevice: onDevice)
        defer { r.f.temp.remove() }
        let session = try await r.pendingSession()
        _ = try await r.f.store.updateSession(session.id) { session in
            session.agents[0].limit = AgentLimit(kind: .session, resetsAt: Date().addingTimeInterval(3600))
        }
        await r.namer.start(session: session.id, prompt: "fix it", match: nil, renameBranch: true)
        await r.namer.waitForIdle()
        #expect(await onDevice.calls.map(\.model) == ["apple"])
        #expect(await r.generator.calls.isEmpty)
        #expect(try await r.stored(session.id).name == "placeholder")
    }
}
