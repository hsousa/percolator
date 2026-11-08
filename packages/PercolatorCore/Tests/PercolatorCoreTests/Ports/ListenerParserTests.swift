import Testing

@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct ListenerParserTests {
    @Test func parsesIPv4Loopback() {
        let out = "p100\ncnode\nn127.0.0.1:5173\n"
        #expect(ListenerParser.parse(out) == [Listener(pid: 100, command: "node", port: 5173)])
    }

    @Test func parsesWildcard() {
        let out = "p100\ncnode\nn*:3000\n"
        #expect(ListenerParser.parse(out) == [Listener(pid: 100, command: "node", port: 3000)])
    }

    @Test func parsesIPv6LoopbackAndWildcard() {
        let out = "p7\ncbun\nn[::1]:8080\nn[::]:80\n"
        #expect(ListenerParser.parse(out).map(\.port) == [8080, 80])
    }

    @Test func parsesLocalhostName() {
        #expect(ListenerParser.parse("p1\nca\nnlocalhost:4000\n").map(\.port) == [4000])
    }

    @Test func dropsOtherAddresses() {
        let out = "p1\ncnode\nn192.168.1.5:3000\nn10.0.0.2:3001\nn[fe80::1]:3002\nn127.0.0.1:3003\n"
        #expect(ListenerParser.parse(out).map(\.port) == [3003])
    }

    @Test func dedupesByPidAndPort() {
        let out = "p1\ncnode\nn*:3000\nn[::]:3000\nn127.0.0.1:3000\np2\ncnode\nn*:3000\n"
        #expect(ListenerParser.parse(out) == [
            Listener(pid: 1, command: "node", port: 3000),
            Listener(pid: 2, command: "node", port: 3000),
        ])
    }

    /// Shape of real `lsof -nP -iTCP -sTCP:LISTEN -F pcn` output: `f<fd>` precedes each `n` (IPv4 and IPv6 sockets of one port).
    @Test func parsesRealOutputWithFileDescriptorLines() {
        let out = """
            p699
            crapportd
            f11
            n*:53295
            f12
            n*:53295
            f23
            n*:53099
            p826
            cControlCenter
            f9
            n*:7000
            f10
            n*:7000
            p4242
            cnode
            f21
            n127.0.0.1:5173
            f22
            n[::1]:5173

            """
        #expect(ListenerParser.parse(out) == [
            Listener(pid: 699, command: "rapportd", port: 53295),
            Listener(pid: 699, command: "rapportd", port: 53099),
            Listener(pid: 826, command: "ControlCenter", port: 7000),
            Listener(pid: 4242, command: "node", port: 5173),
        ])
    }

    @Test func multipleProcesses() {
        let out = "p1\ncnode\nn*:3000\np2\ncpython\nn127.0.0.1:8000\n"
        #expect(ListenerParser.parse(out).map(\.command) == ["node", "python"])
    }

    @Test func ignoresMalformedLines() {
        let out = "garbage\np1\ncnode\nn*:notaport\nn*\nn:3000\nn*:0\nn*:70000\nx5\n\nn*:3000\n"
        #expect(ListenerParser.parse(out) == [Listener(pid: 1, command: "node", port: 3000)])
    }

    @Test func ignoresNameBeforePid() {
        #expect(ListenerParser.parse("n*:3000\n").isEmpty)
    }

    @Test func emptyInput() {
        #expect(ListenerParser.parse("").isEmpty)
    }

    @Test func missingCommandIsEmpty() {
        #expect(ListenerParser.parse("p1\nn*:3000\n") == [Listener(pid: 1, command: "", port: 3000)])
    }

    @Test func dropsConnectionLines() {
        let out = "p1\ncnode\nn127.0.0.1:5173->127.0.0.1:50000\nn[::1]:3000->[::1]:6000\nn*:4000\n"
        #expect(ListenerParser.parse(out).map(\.port) == [4000])
    }
}
