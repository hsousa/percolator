import Darwin
import PercolatorProtocol
import Testing

@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct PortAttributionTests {
    private let host = HostID(rawValue: "h")
    private func session(_ name: String) -> SessionID { SessionID(host: host, local: name) }
    private func terminal(_ name: String) -> ServerSource { .terminal(TerminalID(host: host, local: name)) }

    @Test func nestedDescendantAttributed() {
        let tree = ProcessTree(parent: [10: 1, 11: 10, 12: 11])
        let source = terminal("t")
        let result = PortAttribution.attribute(
            listeners: [Listener(pid: 12, command: "vite", port: 5173)],
            tree: tree,
            roots: [session("s"): [SessionRoot(pid: 10, source: source)]]
        )
        #expect(result[session("s")] == [
            DiscoveredServer(port: 5173, url: "http://localhost:5173", processName: "vite", pid: 12, source: source),
        ])
    }

    @Test func rootItselfListening() {
        let tree = ProcessTree(parent: [10: 1])
        let result = PortAttribution.attribute(
            listeners: [Listener(pid: 10, command: "node", port: 3000)],
            tree: tree,
            roots: [session("s"): [SessionRoot(pid: 10, source: terminal("t"))]]
        )
        #expect(result[session("s")]?.first?.pid == 10)
    }

    @Test func unrelatedListenerDropped() {
        let tree = ProcessTree(parent: [10: 1, 20: 1])
        let result = PortAttribution.attribute(
            listeners: [Listener(pid: 20, command: "other", port: 9000)],
            tree: tree,
            roots: [session("s"): [SessionRoot(pid: 10, source: terminal("t"))]]
        )
        #expect(result.isEmpty)
    }

    @Test func sharedRootPidGoesToLowestSessionThenFirstRoot() {
        let tree = ProcessTree(parent: [10: 1, 11: 10])
        let listeners = [Listener(pid: 11, command: "vite", port: 5173)]
        for _ in 0..<20 {
            let result = PortAttribution.attribute(
                listeners: listeners,
                tree: tree,
                roots: [
                    session("b"): [SessionRoot(pid: 10, source: terminal("tb"))],
                    session("a"): [SessionRoot(pid: 10, source: terminal("ta1")), SessionRoot(pid: 10, source: terminal("ta2"))],
                ]
            )
            #expect(result[session("a")]?.map(\.source) == [terminal("ta1")])
            #expect(result[session("b")] == nil)
        }
    }

    @Test func twoSessionsSortedByPort() {
        let tree = ProcessTree(parent: [10: 1, 11: 10, 12: 10, 20: 1, 21: 20])
        let result = PortAttribution.attribute(
            listeners: [
                Listener(pid: 12, command: "x", port: 4000),
                Listener(pid: 11, command: "y", port: 3000),
                Listener(pid: 21, command: "z", port: 5000),
            ],
            tree: tree,
            roots: [
                session("s1"): [SessionRoot(pid: 10, source: terminal("a"))],
                session("s2"): [SessionRoot(pid: 20, source: terminal("b"))],
            ]
        )
        #expect(result[session("s1")]?.map(\.port) == [3000, 4000])
        #expect(result[session("s2")]?.map(\.port) == [5000])
    }

    @Test func nearestRootWins() {
        let tree = ProcessTree(parent: [10: 1, 11: 10, 12: 11])
        let inner: ServerSource = .agent(AgentID(host: host, local: "inner"))
        let result = PortAttribution.attribute(
            listeners: [Listener(pid: 12, command: "x", port: 3000)],
            tree: tree,
            roots: [session("s"): [SessionRoot(pid: 10, source: terminal("outer")), SessionRoot(pid: 11, source: inner)]]
        )
        #expect(result[session("s")]?.first?.source == inner)
    }

    @Test func parentCycleTerminates() {
        let tree = ProcessTree(parent: [10: 11, 11: 10])
        #expect(tree.ancestry(of: 10) == [10, 11])
        let result = PortAttribution.attribute(
            listeners: [Listener(pid: 10, command: "x", port: 3000)],
            tree: tree,
            roots: [session("s"): [SessionRoot(pid: 99, source: terminal("t"))]]
        )
        #expect(result.isEmpty)
    }

    @Test func ancestrySelfFirst() {
        let tree = ProcessTree(parent: [3: 2, 2: 1, 1: 0])
        #expect(tree.ancestry(of: 3) == [3, 2, 1])
        #expect(tree.ancestry(of: 50) == [50])
    }

    @Test func liveContainsCurrentProcess() {
        let tree = ProcessTree.live()
        let me = getpid()
        #expect(tree.parent[me] == getppid())
        #expect(tree.group[me] == getpgrp())
        #expect(tree.session[me] == getsid(0))
    }

    // Orphans (#257): `npm run dev &` from an agent's bash ends up reparented to launchd.

    @Test func orphanInAgentProcessGroupAttributedToAgent() {
        let agent: ServerSource = .agent(AgentID(host: host, local: "a"))
        let tree = ProcessTree(parent: [10: 1, 30: 1], group: [10: 10, 30: 10], session: [10: 5, 30: 5])
        let result = PortAttribution.attribute(
            listeners: [Listener(pid: 30, command: "node", port: 3000)],
            tree: tree,
            roots: [session("s"): [SessionRoot(pid: 10, source: agent)]]
        )
        #expect(result[session("s")]?.map(\.source) == [agent])
    }

    @Test func orphanInTerminalSessionAttributedToTerminal() {
        // Interactive shells give background jobs their own group, so only the session id still names the shell.
        let tree = ProcessTree(parent: [10: 1, 30: 1], group: [10: 10, 30: 30], session: [10: 10, 30: 10])
        let result = PortAttribution.attribute(
            listeners: [Listener(pid: 30, command: "vite", port: 5173)],
            tree: tree,
            roots: [session("s"): [SessionRoot(pid: 10, source: terminal("t"))]]
        )
        #expect(result[session("s")]?.map(\.source) == [terminal("t")])
    }

    @Test func orphanInNoRootGroupOrSessionDropped() {
        let tree = ProcessTree(parent: [10: 1, 30: 1], group: [10: 10, 30: 30], session: [10: 10, 30: 30])
        let result = PortAttribution.attribute(
            listeners: [Listener(pid: 30, command: "postgres", port: 5432)],
            tree: tree,
            roots: [session("s"): [SessionRoot(pid: 10, source: terminal("t"))]]
        )
        #expect(result.isEmpty)
    }

    @Test func parentChainMatchPreferredOverGroupMatch() {
        // Listener 31 is a child of terminal 20 but sits in agent 10's group: the parent chain wins.
        let agent: ServerSource = .agent(AgentID(host: host, local: "a"))
        let tree = ProcessTree(parent: [10: 1, 20: 1, 31: 20], group: [10: 10, 20: 20, 31: 10], session: [31: 10])
        let result = PortAttribution.attribute(
            listeners: [Listener(pid: 31, command: "x", port: 3000)],
            tree: tree,
            roots: [
                session("a"): [SessionRoot(pid: 10, source: agent)],
                session("b"): [SessionRoot(pid: 20, source: terminal("t"))],
            ]
        )
        #expect(result[session("b")]?.map(\.source) == [terminal("t")])
        #expect(result[session("a")] == nil)
    }

    @Test func groupMatchPreferredOverSessionMatch() {
        let agent: ServerSource = .agent(AgentID(host: host, local: "a"))
        let tree = ProcessTree(parent: [10: 1, 20: 1, 30: 1], group: [30: 10], session: [30: 20])
        let result = PortAttribution.attribute(
            listeners: [Listener(pid: 30, command: "x", port: 3000)],
            tree: tree,
            roots: [
                session("a"): [SessionRoot(pid: 10, source: agent)],
                session("b"): [SessionRoot(pid: 20, source: terminal("t"))],
            ]
        )
        #expect(result[session("a")]?.map(\.source) == [agent])
        #expect(result[session("b")] == nil)
    }
}
