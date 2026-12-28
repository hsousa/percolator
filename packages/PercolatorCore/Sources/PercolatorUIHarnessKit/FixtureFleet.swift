import Foundation
import PercolatorProtocol

/// What the harness's HTTP routes drive (a fake in tests).
public protocol FixtureProvider: Sendable {
    func start(_ spec: FixtureSpec) async throws -> FixtureInfo
    /// The demo scene (#1182) from the checked-in `DemoWorld.file`.
    func startDemo(_ options: DemoSceneOptions) async throws -> DemoSceneInfo
    /// False when no running fixture has that id.
    func stop(_ id: String) async -> Bool
    /// Sends a prompt to a session's agent (#438); false when no running fixture has that id.
    func prompt(_ id: String, _ prompt: FixturePrompt) async throws -> Bool
    /// A file of one of the fixture's repos as on disk (#1173); nil when no running fixture has that id.
    func readFile(_ id: String, _ read: FixtureFileRead) async throws -> FixtureFileContent?
    /// Opens a file's preview tab in a session (#1173); false when no running fixture has that id.
    func openPreview(_ id: String, _ open: FixturePreviewOpen) async throws -> Bool
    /// Opens a browser tab at a URL in a session (#1647); false when no running fixture has that id.
    func openBrowser(_ id: String, _ open: FixtureBrowserOpen) async throws -> Bool
    /// A session's daemon layout (#1263); nil when no running fixture has that id.
    func layout(_ id: String, _ read: FixtureLayoutRead) async throws -> SessionLayout?
    /// Restarts the fixture's daemon with the person-only gate on (#1141); false when no running fixture has that id.
    func personGate(_ id: String) async throws -> Bool
    /// A plain local client asks for a person-only change (#1141); nil when no running fixture has that id.
    func personAsk(_ id: String) async throws -> FixturePersonOutcome?
    /// Asks the fixture's daemon to restart once idle, holding new prompts (#1248); false when no running fixture has
    /// that id.
    func restartWhenIdle(_ id: String) async throws -> Bool
    /// Moves a `FixtureSpec.queuedSession` on and reads its queue (#1593); nil when no running fixture has that id.
    func mergeQueue(_ id: String, _ step: FixtureQueueStep) async throws -> FixtureQueueState?
    /// Sets a simulator's status bar (9:41) and appearance (#1185, iOS captures); throws when `simctl` fails.
    func look(udid: String, _ look: SimulatorLook) async throws
    /// Posts a notification to an app on a simulator (#1214, iOS captures); throws when `simctl` fails.
    func push(udid: String, _ push: SimulatorPush) async throws
}

/// Every fixture daemon one harness runs, by id. A start that fails leaves nothing behind (process and home); `stopAll`
/// (harness exit) stops whatever tests left running.
public actor FixtureFleet: FixtureProvider {
    private let binary: URL
    private let homeRoot: URL
    private let startupTimeout: Duration
    private var daemons: [String: FixtureDaemon] = [:]

    public init(
        binary: URL, homeRoot: URL = URL(fileURLWithPath: "/tmp", isDirectory: true), startupTimeout: Duration = .seconds(30)
    ) {
        self.binary = binary
        self.homeRoot = homeRoot
        self.startupTimeout = startupTimeout
    }

    public var ids: [String] { daemons.keys.sorted() }

    func daemon(_ id: String) -> FixtureDaemon? { daemons[id] }

    public func start(_ spec: FixtureSpec) async throws -> FixtureInfo {
        let daemon = try FixtureDaemon(binary: binary, homeRoot: homeRoot)
        if spec.demoSidebar { await daemon.seedDemoSidebar() }
        do {
            let port = try await daemon.start(timeout: startupTimeout)
            let info = try await daemon.seed(spec, remotePort: port)
            daemons[info.id] = daemon
            return info
        } catch {
            await daemon.stop()
            throw error
        }
    }

    public func startDemo(_ options: DemoSceneOptions) async throws -> DemoSceneInfo {
        try await startDemo(try DemoWorld.load(), options: options)
    }

    /// The demo scene (#1182): `world` seeded into a fresh daemon that runs this Mac's real simulator tools.
    public func startDemo(_ world: DemoWorld, options: DemoSceneOptions) async throws -> DemoSceneInfo {
        let daemon = try FixtureDaemon(binary: binary, homeRoot: homeRoot)
        await daemon.useRealSimulator()
        do {
            try await daemon.prepareDemo(world)
            _ = try await daemon.start(timeout: startupTimeout)
            let info = try await daemon.seedDemo(world, options: options, remoteTimeout: startupTimeout)
            daemons[info.id] = daemon
            return info
        } catch {
            await daemon.stop()
            throw error
        }
    }

    public func stop(_ id: String) async -> Bool {
        guard let daemon = daemons.removeValue(forKey: id) else { return false }
        await daemon.stop()
        return true
    }

    public func prompt(_ id: String, _ prompt: FixturePrompt) async throws -> Bool {
        guard let daemon = daemons[id] else { return false }
        try await daemon.prompt(prompt)
        return true
    }

    public func readFile(_ id: String, _ read: FixtureFileRead) async throws -> FixtureFileContent? {
        guard let daemon = daemons[id] else { return nil }
        return try await daemon.readFile(read)
    }

    public func layout(_ id: String, _ read: FixtureLayoutRead) async throws -> SessionLayout? {
        guard let daemon = daemons[id] else { return nil }
        return try await daemon.layout(read)
    }

    public func openPreview(_ id: String, _ open: FixturePreviewOpen) async throws -> Bool {
        guard let daemon = daemons[id] else { return false }
        try await daemon.openPreview(open)
        return true
    }

    public func openBrowser(_ id: String, _ open: FixtureBrowserOpen) async throws -> Bool {
        guard let daemon = daemons[id] else { return false }
        try await daemon.openBrowser(open)
        return true
    }

    public func personGate(_ id: String) async throws -> Bool {
        guard let daemon = daemons[id] else { return false }
        try await daemon.restartWithPersonGate(timeout: startupTimeout)
        return true
    }

    /// `/usr/bin/xcrun` directly (never the shims: a status bar and an appearance, no queue).
    public func look(udid: String, _ look: SimulatorLook) async throws {
        for command in look.simctlCommands(udid: udid) {
            _ = try await DemoSimulator.run(["/usr/bin/xcrun"] + command)
        }
    }

    /// `/usr/bin/xcrun simctl push` with the payload in a temporary file (removed after).
    public func push(udid: String, _ push: SimulatorPush) async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "harness-push-\(UUID().uuidString).json")
        try push.payload().write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        _ = try await DemoSimulator.run(["/usr/bin/xcrun"] + push.simctlCommand(udid: udid, payloadPath: file.path))
    }

    public func restartWhenIdle(_ id: String) async throws -> Bool {
        guard let daemon = daemons[id] else { return false }
        try await daemon.restartWhenIdle()
        return true
    }

    public func mergeQueue(_ id: String, _ step: FixtureQueueStep) async throws -> FixtureQueueState? {
        guard let daemon = daemons[id] else { return nil }
        return try await daemon.mergeQueue(step)
    }

    public func personAsk(_ id: String) async throws -> FixturePersonOutcome? {
        guard let daemon = daemons[id] else { return nil }
        return try await daemon.personAsk()
    }

    public func stopAll() async {
        let all = daemons.values
        daemons = [:]
        for daemon in all { await daemon.stop() }
    }
}
