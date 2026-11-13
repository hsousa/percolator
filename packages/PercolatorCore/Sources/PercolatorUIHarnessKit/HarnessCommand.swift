import Darwin
import Foundation

/// `percolator-ui-harness --daemon <percolatord> --port-file <path> [--home-root <dir>] [--port <n>]`: serves
/// `HarnessRouter` until SIGTERM/SIGINT, then stops every fixture daemon and removes the port file. The port file is
/// written (atomically, `<port> <token>\n`) once the listener is bound: `scripts/test.sh --ui-ios` waits for it (and
/// keeps it in its 0700 temp root). The token is fresh per run; every request needs it (`HarnessServer`).
public struct HarnessCommand: Equatable, Sendable {
    public var daemon: URL
    public var portFile: URL
    public var homeRoot: URL
    public var port: UInt16

    public static let usage = "usage: percolator-ui-harness --daemon <percolatord> --port-file <path> [--home-root <dir>] [--port <n>]"

    public struct UsageError: Error, Equatable, CustomStringConvertible {
        public var message: String
        public var description: String { "\(message)\n\(HarnessCommand.usage)" }
    }

    /// `arguments` without the program name.
    public init(arguments: [String]) throws(UsageError) {
        var values: [String: String] = [:]
        var rest = arguments[...]
        while let flag = rest.popFirst() {
            guard ["--daemon", "--port-file", "--home-root", "--port"].contains(flag) else {
                throw UsageError(message: "unknown argument \(flag)")
            }
            guard let value = rest.popFirst(), !value.isEmpty else { throw UsageError(message: "\(flag) needs a value") }
            values[flag] = value
        }
        guard let daemon = values["--daemon"] else { throw UsageError(message: "--daemon is required") }
        guard let portFile = values["--port-file"] else { throw UsageError(message: "--port-file is required") }
        var port: UInt16 = 0
        if let text = values["--port"] {
            guard let value = UInt16(text) else { throw UsageError(message: "--port must be 0-65535") }
            port = value
        }
        self.daemon = URL(fileURLWithPath: daemon)
        self.portFile = URL(fileURLWithPath: portFile)
        homeRoot = URL(fileURLWithPath: values["--home-root"] ?? "/tmp", isDirectory: true)
        self.port = port
    }

    /// Serves until `stopSignal` returns (the executable passes a SIGTERM/SIGINT wait), then cleans up.
    public func run(until stopSignal: @Sendable () async -> Void) async throws {
        guard FileManager.default.isExecutableFile(atPath: daemon.path) else {
            throw UsageError(message: "--daemon \(daemon.path) is not executable")
        }
        let fleet = FixtureFleet(binary: daemon, homeRoot: homeRoot)
        let router = HarnessRouter(fixtures: fleet)
        let token = Self.makeToken()
        let server = try await HarnessServer.start(port: port, token: token) { await router.handle($0) }
        do {
            try Data("\(server.port) \(token)\n".utf8).write(to: portFile, options: .atomic)
        } catch {
            server.stop()
            throw error
        }
        await stopSignal()
        server.stop()
        await fleet.stopAll()
        try? FileManager.default.removeItem(at: portFile)
    }

    /// 256 bits from the system CSPRNG, lowercase hex.
    static func makeToken() -> String {
        var generator = SystemRandomNumberGenerator()
        return (0..<32).map { _ in String(format: "%02x", UInt8.random(in: .min ... .max, using: &generator)) }.joined()
    }

    /// Returns on the first SIGTERM or SIGINT (both ignored by default handling from then on). Not unit-tested (it
    /// would ignore SIGTERM in the test process): every `test.sh --ui-ios` run ends the harness this way.
    public static func waitForTermination() async {
        signal(SIGTERM, SIG_IGN)
        signal(SIGINT, SIG_IGN)
        let (signals, received) = AsyncStream.makeStream(of: Void.self)
        let sources = [SIGTERM, SIGINT].map { DispatchSource.makeSignalSource(signal: $0, queue: .main) }
        for source in sources {
            source.setEventHandler { received.yield() }
            source.resume()
        }
        for await _ in signals { break }
        sources.forEach { $0.cancel() }
    }
}
