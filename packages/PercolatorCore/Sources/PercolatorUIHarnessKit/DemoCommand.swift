import Foundation

/// `percolator-ui-harness demo --daemon <percolatord> [--home-root <dir>] [--world <file>] [--no-simulator] [--no-browser]`
/// (#1182): boots the demo scene, prints its `DemoSceneInfo` (JSON, one line) and the Mac app's launch command, then
/// holds it until SIGTERM/SIGINT and tears it down (daemon, home, page server, simulator).
public struct DemoCommand: Equatable, Sendable {
    public var daemon: URL
    public var homeRoot: URL
    public var world: URL
    public var options: DemoSceneOptions

    public static let usage =
        "usage: percolator-ui-harness demo --daemon <percolatord> [--home-root <dir>] [--world <file>] [--no-simulator] [--no-browser]"

    /// `arguments` after `demo`.
    public init(arguments: [String]) throws(HarnessCommand.UsageError) {
        var values: [String: String] = [:]
        var options = DemoSceneOptions()
        var rest = arguments[...]
        while let flag = rest.popFirst() {
            switch flag {
            case "--no-simulator": options.simulator = false
            case "--no-browser": options.browser = false
            case "--daemon", "--home-root", "--world":
                guard let value = rest.popFirst(), !value.isEmpty else { throw .init(message: "\(flag) needs a value") }
                values[flag] = value
            default:
                throw .init(message: "unknown argument \(flag)")
            }
        }
        guard let daemon = values["--daemon"] else { throw .init(message: "--daemon is required") }
        self.daemon = URL(fileURLWithPath: daemon)
        homeRoot = URL(fileURLWithPath: values["--home-root"] ?? "/tmp", isDirectory: true)
        world = values["--world"].map { URL(fileURLWithPath: $0) } ?? DemoWorld.file
        self.options = options
    }

    /// Boots the scene, prints how to reach it, waits for `stopSignal`, then stops it.
    public func run(until stopSignal: @escaping @Sendable () async -> Void) async throws {
        guard FileManager.default.isExecutableFile(atPath: daemon.path) else {
            throw HarnessCommand.UsageError(message: "--daemon \(daemon.path) is not executable")
        }
        let world = try DemoWorld.load(from: world)
        let fleet = FixtureFleet(binary: daemon, homeRoot: homeRoot, startupTimeout: .seconds(60))
        // Listening before the seed: a stop while it runs (the build, the simulator boot) waits for it, then tears down,
        // never killing the harness with a device and a daemon left behind.
        let stop = Task { await stopSignal() }
        let info: DemoSceneInfo
        do {
            info = try await fleet.startDemo(world, options: options)
        } catch {
            stop.cancel()
            throw error
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        // Unbuffered: a script waits for these lines in a file while the scene runs.
        let text = String(decoding: try encoder.encode(info), as: UTF8.self)
            + "\nDemo scene up. Open the Mac app on it:\n  \(info.launchCommand)\nCtrl-C stops it.\n"
        FileHandle.standardOutput.write(Data(text.utf8))
        await stop.value
        await fleet.stopAll()
    }
}
