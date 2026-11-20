import Foundation
import Slots
import Testing
@testable import PercolatorCore

/// `SlotMonitor.ticketWorktrees` (#801): what a disposable sweep checks before touching a checkout.
@Suite(.serialized, .timeLimit(.minutes(1))) struct SlotTicketWorktreesTests {
    @Test func listsTheWorktreeOfEveryWaitingAndRunningTicket() async throws {
        let rig = try await SlotRig.make()
        defer { rig.temp.remove() }
        let monitor = rig.monitor()
        #expect(await monitor.ticketWorktrees() == [], "no store yet reads as no tickets")

        let first = try rig.enqueue(in: rig.projectPath)
        defer { first.release() }
        let second = try rig.enqueue(in: rig.worktreePath + "/App")
        defer { second.release() }
        #expect(Set(await monitor.ticketWorktrees() ?? []) == [
            TicketPlace(worktree: rig.projectPath, running: false), TicketPlace(worktree: rig.worktreePath + "/App", running: false),
        ])
        // #810: an admitted ticket runs; a session-scoped prune is blocked only by those.
        #expect(try first.tryAdmit(budget: 1, now: Date()) == .admitted)
        #expect(Set(await monitor.ticketWorktrees() ?? []) == [
            TicketPlace(worktree: rig.projectPath, running: true), TicketPlace(worktree: rig.worktreePath + "/App", running: false),
        ])
        await monitor.shutdown()
    }

    @Test func anUnreadableStoreIsNil() async throws {
        let rig = try await SlotRig.make()
        defer { rig.temp.remove() }
        // The store root is a file: listing its pools fails with ENOTDIR.
        let root = rig.temp.url.appending(path: "blocked")
        try Data().write(to: root)
        let monitor = SlotMonitor(store: SlotStore(root: root), sessions: rig.state, signal: { _, _ in 0 }, pollInterval: .seconds(2))
        #expect(await monitor.ticketWorktrees() == nil)
        await monitor.shutdown()
    }
}
