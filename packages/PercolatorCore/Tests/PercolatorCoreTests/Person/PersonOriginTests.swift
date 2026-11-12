import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// Where a person approval's asker runs (#500), against hand-built process trees, and the prompt's words for it.
@Suite(.timeLimit(.minutes(1))) struct PersonOriginTests {
    static let host = HostID(rawValue: "t")
    static let session = SessionID(host: host, local: "s")
    static let terminal = TerminalID(host: host, local: "term")
    static let agent = AgentID(host: host, local: "a")
    /// Shell 500 in a terminal, agent 600; launchd is 1.
    static let roots: [SessionID: [SessionRoot]] = [
        session: [SessionRoot(pid: 500, source: .terminal(terminal)), SessionRoot(pid: 600, source: .agent(agent))]
    ]
    static let python = PersonOrigin.Program(name: "python3", tty: "ttys003")

    static func place(_ pid: Int32, _ tree: ProcessTree, program: PersonOrigin.Program? = python) -> PersonOrigin.Place {
        PersonOrigin.place(of: pid, tree: tree, roots: roots, program: { _ in program })
    }

    @Test func theShellItselfIsInItsTerminal() {
        #expect(Self.place(500, ProcessTree(parent: [500: 1])) == .terminal(Self.terminal, session: Self.session))
    }

    @Test func aProgramUnderTheShellIsInItsTerminal() {
        let tree = ProcessTree(parent: [502: 501, 501: 500, 500: 1])
        #expect(Self.place(502, tree) == .terminal(Self.terminal, session: Self.session))
    }

    @Test func aProgramAnAgentRanIsTheAgents() {
        let tree = ProcessTree(parent: [701: 700, 700: 600, 600: 1])
        #expect(Self.place(701, tree) == .agent(Self.agent, session: Self.session))
    }

    @Test func anOrphanOfTheShellIsPlacedByItsSession() {
        let tree = ProcessTree(parent: [800: 1, 500: 1], group: [800: 800], session: [800: 500])
        #expect(Self.place(800, tree) == .terminal(Self.terminal, session: Self.session))
    }

    @Test func aProgramOutsideEverySessionIsNamed() {
        let tree = ProcessTree(parent: [900: 899, 899: 1, 500: 1])
        #expect(Self.place(900, tree) == .program(Self.python))
    }

    @Test func aProgramThatCantBeReadIsUnknown() {
        #expect(Self.place(900, ProcessTree(parent: [:]), program: nil) == .unknown)
    }

    static func stored(name: String = "snout", tab: String = "zsh") -> Session {
        let date = Date(timeIntervalSince1970: 0)
        return Session(
            id: session, projectID: ProjectID(host: host, local: "p"), name: name, workspace: .root, status: .idle, agents: [],
            terminals: [TerminalInfo(id: terminal, name: tab, command: nil, cwd: "/", createdAt: date)],
            createdAt: date, lastActivityAt: date
        )
    }

    @Test func aTerminalReadsAsItsSessionAndTab() {
        let place = PersonOrigin.Place.terminal(Self.terminal, session: Self.session)
        #expect(PersonOrigin.text(place, session: Self.stored()) == "from the shell in “snout” ▸ “zsh”")
    }

    @Test func aTerminalWhoseSessionIsGoneStillSaysTerminal() {
        let place = PersonOrigin.Place.terminal(Self.terminal, session: Self.session)
        #expect(PersonOrigin.text(place, session: nil) == "from the shell in a session ▸ a terminal")
    }

    @Test func clientChosenNamesAreCleaned() {
        let place = PersonOrigin.Place.terminal(Self.terminal, session: Self.session)
        let text = PersonOrigin.text(place, session: Self.stored(name: "snout\u{202E}\n", tab: String(repeating: "z", count: 200)))
        #expect(text == "from the shell in “snout” ▸ “\(String(repeating: "z", count: 60))”")
    }

    @Test func anAgentsProgramReadsAsTheAgentsSession() {
        let place = PersonOrigin.Place.agent(Self.agent, session: Self.session)
        #expect(PersonOrigin.text(place, session: Self.stored()) == "from a program an agent ran in “snout”")
    }

    @Test func aProgramReadsAsItsNameAndTerminal() {
        #expect(PersonOrigin.text(.program(Self.python), session: nil) == "from “python3” on ttys003, outside Percolator")
        let detached = PersonOrigin.Program(name: "python3", tty: nil)
        #expect(PersonOrigin.text(.program(detached), session: nil) == "from “python3” on this Mac, outside Percolator")
    }

    @Test func aHostileProgramNameIsCleaned() {
        let hostile = PersonOrigin.Program(name: "\u{202E}\u{1B}[2J", tty: "tty\n01")
        #expect(PersonOrigin.text(.program(hostile), session: nil) == "from “[2J” on tty01, outside Percolator")
        let nameless = PersonOrigin.Program(name: "", tty: nil)
        #expect(PersonOrigin.text(.program(nameless), session: nil) == "from a program on this Mac, outside Percolator")
    }

    @Test func unknownIsTheGenericOrigin() {
        #expect(PersonOrigin.text(.unknown, session: nil) == PersonOrigin.unknownLocal)
    }

    // MARK: The live peer

    @Test func thisProcessIsItsOwnCurrentPeer() throws {
        let peer = PeerProcess(pid: getpid(), startTime: HostPeer.startTime(of: getpid()))
        #expect(peer.isCurrent)
        let program = try #require(PeerProcess.program(of: getpid()))
        #expect(!program.name.isEmpty)
    }

    @Test func aReusedOrVanishedPidIsNotCurrent() async {
        #expect(!PeerProcess(pid: getpid(), startTime: 1).isCurrent)
        #expect(!PeerProcess(pid: getpid(), startTime: nil).isCurrent)
        let roots: @Sendable () async -> [SessionID: [SessionRoot]] = { Self.roots }
        #expect(await Daemon.place(of: PeerProcess(pid: getpid(), startTime: 1), roots: roots) == .unknown)
        #expect(await Daemon.place(of: nil, roots: roots) == .unknown)
    }

    @Test func theLivePeerIsPlacedAmongTheRoots() async {
        let peer = PeerProcess(pid: getpid(), startTime: HostPeer.startTime(of: getpid()))
        let mine: [SessionID: [SessionRoot]] = [Self.session: [SessionRoot(pid: getpid(), source: .terminal(Self.terminal))]]
        #expect(await Daemon.place(of: peer, roots: { mine }) == .terminal(Self.terminal, session: Self.session))
    }
}
