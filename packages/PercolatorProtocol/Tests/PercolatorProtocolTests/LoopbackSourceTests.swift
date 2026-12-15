import Foundation
import Network
import Testing
@testable import PercolatorProtocol

/// #789: loopback dials carry a pinned local endpoint (an unpinned Network.framework loopback dial fails with
/// `EADDRINUSE` after heavy machine-wide loopback churn); every other dial is left to the system.
@Suite(.timeLimit(.minutes(1))) struct LoopbackSourceTests {
    @Test(arguments: [
        ("127.0.0.1", NWEndpoint.Host.ipv4(.loopback)),
        ("127.0.0.2", NWEndpoint.Host.ipv4(IPv4Address("127.0.0.2")!)),
        ("127.255.255.254", NWEndpoint.Host.ipv4(IPv4Address("127.255.255.254")!)),
        ("::1", NWEndpoint.Host.ipv6(.loopback)),
        ("[::1]", NWEndpoint.Host.ipv6(.loopback)),
    ])
    func loopbackLiteralsArePinnedToThemselves(host: String, expected: NWEndpoint.Host) {
        let params = NWParameters.tcp
        LoopbackSource.pin(params, forHost: host)
        #expect(params.requiredLocalEndpoint == .hostPort(host: expected, port: .any))
        #expect(LoopbackSource.tcpParameters(forHost: host).requiredLocalEndpoint == .hostPort(host: expected, port: .any))
    }

    @Test(arguments: [
        "128.0.0.1", "126.255.255.255", "192.168.1.5", "10.0.0.1", "100.64.0.1", "fe80::1", "2001:db8::1", "example.com",
        "localhost", "", "[]",
    ])
    func otherHostsAreLeftAlone(host: String) {
        let params = NWParameters.tcp
        LoopbackSource.pin(params, forHost: host)
        #expect(params.requiredLocalEndpoint == nil)
        #expect(LoopbackSource.tcpParameters(forHost: host).requiredLocalEndpoint == nil)
    }

    @Test func webSocketDialsPinOnlyLoopbackURLs() {
        let loopback = WebSocketTransport.dialParameters(url: URL(string: "ws://127.0.0.1:7777")!, headers: [:])
        #expect(loopback.requiredLocalEndpoint == .hostPort(host: .ipv4(.loopback), port: .any))
        let v6 = WebSocketTransport.dialParameters(url: URL(string: "ws://[::1]:7777")!, headers: [:])
        #expect(v6.requiredLocalEndpoint == .hostPort(host: .ipv6(.loopback), port: .any))
        let remote = WebSocketTransport.dialParameters(url: URL(string: "wss://192.168.1.5:7777")!, headers: [:])
        #expect(remote.requiredLocalEndpoint == nil)
        #expect(remote.defaultProtocolStack.applicationProtocols.first is NWProtocolWebSocket.Options)
        #expect(remote.defaultProtocolStack.transportProtocol is NWProtocolTCP.Options)
    }

    /// A pinned dial still reaches its listener, on both loopback families.
    @Test(arguments: ["127.0.0.1", "::1"])
    func pinnedDialsConnect(host: String) async throws {
        let listener = WebSocketListener(host: host, port: 0)
        defer { listener.stop() }
        let port = try await listener.start()
        let urlHost = host.contains(":") ? "[\(host)]" : host
        let transport = try await WebSocketTransport.connect(url: URL(string: "ws://\(urlHost):\(port)")!)
        defer { transport.cancel() }
        let served = try #require(await listener.accepted.first { _ in true })
        defer { served.cancel() }
        try await transport.send(Frame(kind: .data, payload: Data([9])))
        #expect(try await collect(served, count: 1) == [Frame(kind: .data, payload: Data([9]))])
    }

    // MARK: - Guard: every loopback dial in the repo is pinned

    /// Lines of the `NWConnection(…)` calls in `source` that dial a loopback literal with parameters that can't be
    /// pinned: `.tcp`, `NWParameters.tcp`, `.tls` or `WebSocketTransport.parameters(…)` passed straight to `using:`.
    /// Calls passing a named parameters value are not judged (build it with `LoopbackSource`).
    static func unpinnedLoopbackDials(in source: String) -> [Int] {
        let chars = Array(source)
        let opener = Array("NWConnection(")
        var findings: [Int] = []
        var line = 1
        var index = 0
        while index < chars.count {
            let starts = index + opener.count <= chars.count && Array(chars[index..<(index + opener.count)]) == opener
                && (index == 0 || !(chars[index - 1].isLetter || chars[index - 1].isNumber))
            guard starts else {
                if chars[index] == "\n" { line += 1 }
                index += 1
                continue
            }
            var depth = 0
            var end = index + opener.count - 1
            while end < chars.count {
                if chars[end] == "(" { depth += 1 } else if chars[end] == ")" { depth -= 1 }
                if depth == 0 { break }
                end += 1
            }
            let call = String(chars[index..<min(end + 1, chars.count)])
            let code = call.filter { !$0.isWhitespace }
            let loopback = ["\"127.", "//127.", "\"::1\"", "[::1]"].contains { code.contains($0) }
            let unpinned = [
                "using:.tcp)", "using:.tcp,", "using:NWParameters.tcp", "using:.tls", "using:WebSocketTransport.parameters(",
            ].contains { code.contains($0) }
            if loopback, unpinned { findings.append(line) }
            line += call.count { $0 == "\n" }
            index = end + 1
        }
        return findings
    }

    @Test(.offThePool) func everyLoopbackDialInTheRepoIsPinned() throws {
        var files = 0
        var problems: [String] = []
        for directory in ["packages", "apps", "tools"] {
            let root = LayeringGuardTests.repo.appending(path: directory, directoryHint: .isDirectory)
            for file in LayeringGuardTests.swiftFiles(under: root) where !file.path.contains("/.build/") {
                files += 1
                let relative = String(String(file.path.dropFirst(LayeringGuardTests.repo.path.count)).trimmingPrefix("/"))
                guard !relative.hasSuffix("/LoopbackSourceTests.swift") else { continue }
                let source = try String(contentsOf: file, encoding: .utf8)
                // The character scan is slow; most files never dial (this kept the guard under its time limit).
                guard source.contains("NWConnection(") else { continue }
                problems += Self.unpinnedLoopbackDials(in: source).map { "\(relative):\($0)" }
            }
        }
        #expect(files > 500, "scanned only \(files) Swift files: wrong repo root?")
        #expect(problems.isEmpty, """
            An unpinned loopback dial fails EADDRINUSE under parallel lanes (#789): use \
            `LoopbackSource.tcpParameters(forHost:)` or `WebSocketTransport.dialParameters(url:headers:)`:
            \(problems.joined(separator: "\n"))
            """)
    }

    @Test(arguments: [
        "NWConnection(host: \"127.0.0.1\", port: p, using: .tcp)",
        "NWConnection(host: \"127.0.0.1\", port: NWEndpoint.Port(rawValue: port)!, using: .tcp)",
        "NWConnection(to: .url(URL(string: \"ws://127.0.0.1:\\(port)\")!), using: WebSocketTransport.parameters(tls: false, headers: h))",
        "NWConnection(\n    host: \"::1\", port: p,\n    using: NWParameters.tcp\n)",
        "NWConnection(to: .url(URL(string: \"wss://[::1]:9\")!), using: .tls)",
    ])
    func anUnpinnedLoopbackDialIsFlagged(source: String) {
        #expect(!Self.unpinnedLoopbackDials(in: source).isEmpty, Comment(rawValue: source))
    }

    @Test(arguments: [
        "NWConnection(host: \"127.0.0.1\", port: p, using: LoopbackSource.tcpParameters(forHost: \"127.0.0.1\"))",
        "NWConnection(to: .url(url), using: WebSocketTransport.dialParameters(url: url, headers: h))",
        "NWConnection(host: \"192.168.1.2\", port: p, using: .tcp)",
        "NWConnection(to: .unix(path: path), using: .tcp)",
        "NWConnection(host: NWEndpoint.Host(endpoint.host), port: port, using: parameters(forHost: endpoint.host))",
        "MyNWConnection(host: \"127.0.0.1\", using: .tcp)",
    ])
    func aPinnedOrNonLoopbackDialPasses(source: String) {
        #expect(Self.unpinnedLoopbackDials(in: source).isEmpty, Comment(rawValue: source))
    }

    @Test func findingsNameTheCallsLine() {
        let source = "let a = 1\n\nlet c = NWConnection(\n    host: \"127.0.0.1\",\n    using: .tcp\n)\nlet d = NWConnection(host: \"::1\", port: p, using: .tcp)\n"
        #expect(Self.unpinnedLoopbackDials(in: source) == [3, 7])
    }
}
