import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct NeedsReauthTests {
    private static let expired = "Failed to authenticate. API Error: 401 OAuth token has expired. Please run /login"

    /// Points agents at the fake without a config `CLAUDE_CONFIG_DIR`, which would override the account's.
    private func writeConfig(_ f: ManagerFixture) throws {
        let json = #"{"claude": {"binaryPath": "\#(f.fake.executable.path)"}, "env": {"FAKE_CLAUDE_DIR": "\#(f.fake.directory.path)"}}"#
        try json.write(to: f.paths.configFile, atomically: true, encoding: .utf8)
    }

    private func pinnedSession(_ f: ManagerFixture, to account: AccountID?) async throws -> Session {
        let session = try await f.rootSession()
        return try await f.store.updateSession(session.id) { $0.accountID = account }
    }

    /// Prompts the session's agent and waits until the session reaches `status` (the runner reports in order, so
    /// anything it reported before has been recorded by then).
    private func run(_ f: ManagerFixture, _ session: Session, until status: SessionStatus) async throws {
        try await f.manager.prompt(AgentPromptParams(agentID: session.agents[0].id, text: "hello"))
        for _ in 0 ..< 500 {
            if await f.store.session(session.id)?.status == status { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(await f.store.session(session.id)?.status == status)
        await f.agents.stop([session.agents[0].id])
    }

    @Test(.timeLimit(.minutes(1)))
    func anAuthFailureResultFlagsThePinnedAccount() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try writeConfig(f)
        let work = try await f.accounts.create(label: "Work")
        let session = try await pinnedSession(f, to: work.id)
        try f.fake.enqueue(["#await", FakeLine.initialize(), FakeLine.text(Self.expired), FakeLine.errorResult(Self.expired)])
        var events = f.hub.subscribe().makeAsyncIterator()

        try await run(f, session, until: .idle)

        #expect(await f.accounts.account(work.id)?.needsReauth == true)
        #expect(await nextAccounts(&events)?.first { $0.id == work.id }?.needsReauth == true)
        #expect(await f.store.accounts.first { $0.id == work.id }?.needsReauth == true)
    }

    /// The needs-reauth republish carries the default along unchanged (#142): no `accounts.default`, same snapshot value.
    @Test(.timeLimit(.minutes(1)))
    func flaggingAnAccountLeavesTheGlobalDefaultAlone() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try writeConfig(f)
        let work = try await f.accounts.create(label: "Work")
        _ = try await f.accounts.setDefault(work.id)
        let listing = await f.accounts.listing()
        await f.store.setAccounts(listing.accounts, defaultAccountIDs: listing.defaultAccountIDs, revision: listing.revision)
        let session = try await pinnedSession(f, to: work.id)
        try f.fake.enqueue(["#await", FakeLine.initialize(), FakeLine.text(Self.expired), FakeLine.errorResult(Self.expired)])
        var events = f.hub.subscribe().makeAsyncIterator()

        try await run(f, session, until: .idle)

        #expect(await f.accounts.account(work.id)?.needsReauth == true)
        // Everything published up to now: the flagged list, never a default change.
        let last = f.hub.lastSeq
        var published: [Event] = []
        while let event = await events.next() {
            published.append(event.event)
            if event.seq >= last { break }
        }
        #expect(published.contains { if case let .accountsUpdated(list) = $0 { list.first?.needsReauth == true } else { false } })
        #expect(!published.contains { if case .accountsDefault = $0 { true } else { false } })
        #expect(await f.store.snapshot.defaultAccountID == work.id)
    }

    @Test(.timeLimit(.minutes(1)))
    func anAuthFailureOnStderrFlagsThePinnedAccount() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try writeConfig(f)
        let work = try await f.accounts.create(label: "Work")
        let session = try await pinnedSession(f, to: work.id)
        try f.fake.enqueue(["#await", "#stderr Error: OAuth token could not be refreshed (invalid_grant)", "#exit 1"])

        try await run(f, session, until: .stopped)

        #expect(await f.accounts.account(work.id)?.needsReauth == true)
        #expect(await f.store.accounts.first { $0.id == work.id }?.needsReauth == true)
    }

    @Test(.timeLimit(.minutes(1)))
    func anAuthFailureOnTheDefaultAccountChangesNoAccount() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try writeConfig(f)
        let work = try await f.accounts.create(label: "Work")
        let session = try await pinnedSession(f, to: Account.defaultID)
        try f.fake.enqueue(["#await", FakeLine.initialize(), FakeLine.errorResult(Self.expired)])

        try await run(f, session, until: .idle)

        #expect(await f.accounts.list() == [work])
    }

    @Test(.timeLimit(.minutes(1)))
    func otherFailuresLeaveThePinnedAccountAlone() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try writeConfig(f)
        let work = try await f.accounts.create(label: "Work")
        let session = try await pinnedSession(f, to: work.id)
        try f.fake.enqueue(["#await", FakeLine.initialize(), FakeLine.errorResult("API Error: 429 rate limit reached")])

        try await run(f, session, until: .idle)

        #expect(await f.accounts.account(work.id)?.needsReauth == false)
    }
}
