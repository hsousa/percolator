import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// The person approval lifecycle (ADR 0005, #490): answer, first answer wins, expiry, asker gone, cancellation, limits.
@Suite(.timeLimit(.minutes(1))) struct PersonApprovalsTests {
    actor Events {
        private(set) var all: [Event] = []
        func append(_ event: Event) { all.append(event) }
        var requested: [PersonApprovalRequest] {
            all.compactMap { if case .personApprovalRequested(let request) = $0 { request } else { nil } }
        }
        var resolved: [String] {
            all.compactMap { if case .personApprovalResolved(let id) = $0 { id } else { nil } }
        }
    }

    struct Rig {
        let clock = ManualClock()
        let events = Events()
        let approvals: PersonApprovals
        static let start = Date(timeIntervalSince1970: 1_000_000)

        init() {
            let events = events
            approvals = PersonApprovals(publish: { await events.append($0) }, clock: clock, now: { Rig.start })
        }

        /// The open approval once `n` are open.
        func open(_ count: Int = 1) async -> [PersonApprovalRequest] {
            _ = await waitFor { await approvals.count == count }
            return await approvals.pendingRequests()
        }
    }

    static let asker = UUID()

    @Test func allowOnceProceedsAndAnnouncesBothEnds() async throws {
        let rig = Rig()
        async let outcome = rig.approvals.ask(summary: "Turn on remote access", origin: "o", asker: Self.asker)
        let request = try #require(await rig.open().first)
        #expect(request.summary == "Turn on remote access")
        #expect(request.origin == "o")
        #expect(request.expiresAt == Rig.start.addingTimeInterval(60))
        #expect(await rig.approvals.answer(id: request.id, allow: true))
        #expect(await outcome == .allowed)
        await rig.approvals.flush()
        #expect(await rig.events.requested.map(\.id) == [request.id])
        #expect(await rig.events.resolved == [request.id])
        #expect(await rig.approvals.count == 0)
    }

    @Test func denyEndsItDenied() async throws {
        let rig = Rig()
        async let outcome = rig.approvals.ask(summary: "s", origin: "o", asker: Self.asker)
        let request = try #require(await rig.open().first)
        #expect(await rig.approvals.answer(id: request.id, allow: false))
        #expect(await outcome == .denied)
    }

    @Test func theFirstAnswerWins() async throws {
        let rig = Rig()
        async let outcome = rig.approvals.ask(summary: "s", origin: "o", asker: Self.asker)
        let request = try #require(await rig.open().first)
        #expect(await rig.approvals.answer(id: request.id, allow: false))
        #expect(await !rig.approvals.answer(id: request.id, allow: true))
        #expect(await outcome == .denied)
        await rig.approvals.flush()
        #expect(await rig.events.resolved == [request.id])
    }

    @Test func anUnknownIDFindsNothing() async {
        let rig = Rig()
        #expect(await !rig.approvals.answer(id: "nope", allow: true))
    }

    @Test func itExpiresAfterSixtySeconds() async throws {
        let rig = Rig()
        async let outcome = rig.approvals.ask(summary: "s", origin: "o", asker: Self.asker)
        let request = try #require(await rig.open().first)
        await rig.clock.waitForSleepers(1)
        rig.clock.advance(by: .seconds(59))
        #expect(await rig.approvals.count == 1)
        rig.clock.advance(by: .seconds(1))
        #expect(await outcome == .expired)
        #expect(await !rig.approvals.answer(id: request.id, allow: true))
        await rig.approvals.flush()
        #expect(await rig.events.resolved == [request.id])
    }

    @Test func anAnswerCancelsTheExpiry() async throws {
        let rig = Rig()
        async let outcome = rig.approvals.ask(summary: "s", origin: "o", asker: Self.asker)
        let request = try #require(await rig.open().first)
        await rig.clock.waitForSleepers(1)
        #expect(await rig.approvals.answer(id: request.id, allow: true))
        #expect(await outcome == .allowed)
        #expect(await waitFor { rig.clock.sleeperCount == 0 })
    }

    @Test func theAskerLeavingEndsOnlyItsApprovals() async throws {
        let rig = Rig()
        let other = UUID()
        async let mine = rig.approvals.ask(summary: "mine", origin: "o", asker: Self.asker)
        async let theirs = rig.approvals.ask(summary: "theirs", origin: "o", asker: other)
        _ = await rig.open(2)
        await rig.approvals.askerGone(Self.asker)
        #expect(await mine == .askerGone)
        let left = await rig.approvals.pendingRequests()
        #expect(left.map(\.summary) == ["theirs"])
        #expect(await rig.approvals.answer(id: try #require(left.first).id, allow: true))
        #expect(await theirs == .allowed)
    }

    /// Its request was still being classified when the connection ended: it must not wait out the lifetime.
    @Test func anAskAfterTheAskerLeftEndsAtOnce() async {
        let rig = Rig()
        await rig.approvals.askerGone(Self.asker)
        #expect(await rig.approvals.ask(summary: "s", origin: "o", asker: Self.asker) == .askerGone)
        #expect(await rig.approvals.count == 0)
        await rig.approvals.flush()
        #expect(await rig.events.all.isEmpty)
        // A later connection with the same id (none in practice) could ask again once the drain forgot it.
        await rig.approvals.forgetAsker(Self.asker)
        async let outcome = rig.approvals.ask(summary: "s", origin: "o", asker: Self.asker)
        _ = await rig.open()
        await rig.approvals.askerGone(Self.asker)
        #expect(await outcome == .askerGone)
    }

    @Test func cancellingTheAskEndsIt() async throws {
        let rig = Rig()
        let task = Task { await rig.approvals.ask(summary: "s", origin: "o", asker: Self.asker) }
        let request = try #require(await rig.open().first)
        task.cancel()
        #expect(await untilCancelled { await task.value } == .askerGone)
        #expect(await waitFor { await rig.approvals.count == 0 })
        await rig.approvals.flush()
        #expect(await rig.events.resolved == [request.id])
    }

    @Test func anAlreadyCancelledAskRaisesNothing() async {
        let rig = Rig()
        let outcome = await untilCancelled {
            withUnsafeCurrentTask { $0?.cancel() }
            return await rig.approvals.ask(summary: "s", origin: "o", asker: Self.asker)
        }
        #expect(outcome == .askerGone)
        #expect(await rig.approvals.count == 0)
        await rig.approvals.flush()
        #expect(await rig.events.all.isEmpty)
    }

    @Test func oneAskerHoldsAtMostFourOpenApprovals() async {
        let rig = Rig()
        await withTaskGroup(of: PersonApprovals.Outcome.self) { group in
            for index in 0..<PersonApprovals.maxPendingPerAsker {
                group.addTask { await rig.approvals.ask(summary: "\(index)", origin: "o", asker: Self.asker) }
            }
            _ = await rig.open(PersonApprovals.maxPendingPerAsker)
            #expect(await rig.approvals.ask(summary: "more", origin: "o", asker: Self.asker) == .tooMany)
            await rig.approvals.flush()
            #expect(await rig.events.requested.count == PersonApprovals.maxPendingPerAsker)
            await rig.approvals.askerGone(Self.asker)
            for await outcome in group { #expect(outcome == .askerGone) }
        }
    }

    /// Fills the global cap with two approvals from each of four askers (#528).
    private static func fillAcrossAskers(_ rig: Rig, _ group: inout TaskGroup<PersonApprovals.Outcome>) async -> [UUID] {
        let askers = (0..<4).map { _ in UUID() }
        for asker in askers {
            for index in 0..<2 {
                group.addTask { await rig.approvals.ask(summary: "\(index)", origin: "o", asker: asker) }
            }
        }
        _ = await rig.open(PersonApprovals.maxPending)
        return askers
    }

    @Test func manyConnectionsTogetherHoldAtMostEightOpenApprovals() async {
        #expect(PersonApprovals.maxPending == 8)
        let rig = Rig()
        await withTaskGroup(of: PersonApprovals.Outcome.self) { group in
            let askers = await Self.fillAcrossAskers(rig, &group)
            let fresh = UUID()
            #expect(await rig.approvals.ask(summary: "ninth", origin: "o", asker: fresh) == .tooMany)
            await rig.approvals.flush()
            #expect(await rig.events.requested.count == PersonApprovals.maxPending)

            let first = await rig.approvals.pendingRequests().first?.id ?? ""
            #expect(await rig.approvals.answer(id: first, allow: false))
            group.addTask { await rig.approvals.ask(summary: "after answer", origin: "o", asker: fresh) }
            let reopened = await rig.open(PersonApprovals.maxPending)
            #expect(reopened.last?.summary == "after answer")

            for asker in askers + [fresh] { await rig.approvals.askerGone(asker) }
            var outcomes: [PersonApprovals.Outcome] = []
            for await outcome in group { outcomes.append(outcome) }
            #expect(outcomes.filter { $0 == .denied }.count == 1)
            #expect(outcomes.filter { $0 == .askerGone }.count == PersonApprovals.maxPending)
        }
    }

    @Test func aClosedConnectionFreesItsSlotsUnderTheGlobalCap() async {
        let rig = Rig()
        await withTaskGroup(of: PersonApprovals.Outcome.self) { group in
            let askers = await Self.fillAcrossAskers(rig, &group)
            await rig.approvals.askerGone(askers[0])
            _ = await rig.open(PersonApprovals.maxPending - 2)
            let fresh = UUID()
            for index in 0..<2 {
                group.addTask { await rig.approvals.ask(summary: "fresh \(index)", origin: "o", asker: fresh) }
            }
            let reopened = await rig.open(PersonApprovals.maxPending)
            #expect(reopened.filter { $0.summary.hasPrefix("fresh") }.count == 2)
            for asker in askers + [fresh] { await rig.approvals.askerGone(asker) }
            for await outcome in group { #expect(outcome == .askerGone) }
        }
    }
}
