import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// The drain banner's words (#494).
@Suite(.timeLimit(.minutes(1))) struct DaemonDrainMessageTests {
    static let host = HostID(rawValue: "h")
    static let known = SessionID(host: host, local: "s1")
    static let other = SessionID(host: host, local: "s2")
    static let sessions = [
        known: Session(
            id: known, projectID: ProjectID(host: host, local: "p"), name: "fix-login", workspace: .root, status: .running, agents: [],
            createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0)
        ),
    ]

    @Test func theSummaryCountsTurnsAndTasks() {
        let drain = DaemonDrain(action: .restart, blockers: [
            DrainBlocker(kind: .turn, sessionID: Self.known),
            DrainBlocker(kind: .task, sessionID: Self.known, title: "npm run dev"),
            DrainBlocker(kind: .task, sessionID: Self.other, title: "swift test"),
        ])
        #expect(DaemonDrainMessage.summary(drain)
            == "Restarting the daemon once agents are idle: waiting for 1 turn and 2 background tasks.")
        let quit = DaemonDrain(action: .quit, blockers: [DrainBlocker(kind: .housekeeping, sessionID: Self.known)])
        #expect(DaemonDrainMessage.summary(quit) == "Quitting the daemon once agents are idle: waiting for 1 turn.")
        #expect(DaemonDrainMessage.nowTitle(drain) == "Restart Now")
        #expect(DaemonDrainMessage.nowTitle(quit) == "Quit Now")
    }

    @Test func anIdleDrainIsAboutToStop() {
        #expect(DaemonDrainMessage.summary(DaemonDrain(action: .restart, blockers: [])) == "Restarting the daemon…")
        #expect(DaemonDrainMessage.summary(DaemonDrain(action: .quit, blockers: [])) == "Quitting the daemon…")
    }

    @Test func blockersCutByTheDaemonAreCounted() {
        let drain = DaemonDrain(action: .restart, blockers: [DrainBlocker(kind: .turn, sessionID: Self.known)], blockerCount: 4)
        #expect(DaemonDrainMessage.summary(drain) == "Restarting the daemon once agents are idle: waiting for 1 turn and 3 more.")
    }

    @Test func eachLineNamesItsSessionAndWhatRuns() {
        let blockers = [
            DrainBlocker(kind: .turn, sessionID: Self.known),
            DrainBlocker(kind: .task, sessionID: Self.known, title: "npm run dev"),
            DrainBlocker(kind: .task, sessionID: Self.other),
            DrainBlocker(kind: .housekeeping, sessionID: Self.known),
            DrainBlocker(kind: .unknown, sessionID: Self.known),
            DrainBlocker(kind: .turn, sessionID: Self.other),
            DrainBlocker(kind: .turn, sessionID: Self.other),
        ]
        let lines = DaemonDrainMessage.lines(DaemonDrain(action: .restart, blockers: blockers), sessions: Self.sessions)
        #expect(lines == [
            "fix-login: working",
            "fix-login: npm run dev",
            "A session: a background task",
            "fix-login: compacting its conversation",
            "fix-login: working",
            "and 2 more",
        ])
    }

    /// Clones have no session: counted beside the blockers (#1726).
    @Test func runningClonesAreCounted() {
        let both = DaemonDrain(action: .restart, blockers: [DrainBlocker(kind: .turn, sessionID: Self.known)], blockerCount: 5, clones: 2)
        #expect(DaemonDrainMessage.summary(both) == "Restarting the daemon once agents are idle: waiting for 1 turn and 2 clones and 2 more.")
        #expect(DaemonDrainMessage.lines(both, sessions: Self.sessions) == ["fix-login: working", "and 2 more", "2 clones"])
        #expect(DaemonDrainMessage.cutCount(both) == 2)
        let one = DaemonDrain(action: .quit, blockers: [], blockerCount: 1, clones: 1)
        #expect(DaemonDrainMessage.summary(one) == "Quitting the daemon once agents are idle: waiting for 1 clone.")
        #expect(DaemonDrainMessage.lines(one, sessions: [:]) == ["1 clone"])
    }
}
