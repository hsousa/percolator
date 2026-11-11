import CryptoKit
import Foundation

/// Identity of the iphonesimulator SDK the helper is compiled against; part of the cache key.
public struct SDKIdentity: Sendable, Equatable {
    public var path: String
    public var version: String
    public var build: String

    public init(path: String, version: String, build: String) {
        self.path = path
        self.version = version
        self.build = build
    }

    public var identity: String { "\(path)|\(version)|\(build)" }

    static let xcrun = "/usr/bin/xcrun"
    /// Per probe; hello runs three, so its SDK resolution is bounded by 30 s (the daemon's hello budget is 90 s).
    static let queryTimeout: Duration = .seconds(10)

    /// `xcrun --sdk iphonesimulator --show-sdk-path|--show-sdk-version|--show-sdk-build-version`.
    public static func resolve(runner: any CommandRunning) async throws -> SDKIdentity {
        func query(_ flag: String) async throws -> String {
            let result = try await runner.run(xcrun, ["--sdk", "iphonesimulator", flag], timeout: queryTimeout)
            let value = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            guard result.status == 0, !value.isEmpty else {
                throw AXSettingsError("iphonesimulator SDK unavailable (xcrun \(flag) failed)")
            }
            return value
        }
        let path = try await query("--show-sdk-path")
        guard path.hasPrefix("/") else { throw AXSettingsError("iphonesimulator SDK path is not absolute") }
        return SDKIdentity(path: path, version: try await query("--show-sdk-version"),
                           build: try await query("--show-sdk-build-version"))
    }
}

/// The SDK identity: resolved once and cached on success (concurrent callers share one resolution); a failure is kept
/// (`state.error`) and retried by the next `resolve()`.
public final class SDKResolver: @unchecked Sendable {
    private let runner: any CommandRunning
    private let lock = NSLock()
    private var resolved: SDKIdentity?
    private var running: Task<SDKIdentity, any Error>?
    private var failure: String?

    public init(runner: any CommandRunning) { self.runner = runner }

    /// The cached identity and the last failure since it (nil, nil = never tried).
    var state: (sdk: SDKIdentity?, error: String?) { lock.withLock { (resolved, failure) } }

    public func resolve() async throws -> SDKIdentity {
        let task: Task<SDKIdentity, any Error> = lock.withLock {
            if let resolved { return Task { resolved } }
            if let running { return running }
            let created = Task {
                do {
                    let identity = try await SDKIdentity.resolve(runner: self.runner)
                    self.finish(.success(identity))
                    return identity
                } catch {
                    self.finish(.failure(error))
                    throw error
                }
            }
            running = created
            return created
        }
        return try await task.value
    }

    private func finish(_ result: Result<SDKIdentity, any Error>) {
        lock.withLock {
            running = nil
            switch result {
            case .success(let identity): resolved = identity; failure = nil
            case .failure(let error): failure = "\(error)"
            }
        }
    }
}

public struct AXSettingsError: Error, Equatable, CustomStringConvertible {
    public var description: String
    public init(_ description: String) { self.description = description }
}

/// The settings the helper handles (`SimulatorSetting` raw values) and the only values that may reach argv.
public enum AXSettingsKey: String, CaseIterable, Sendable {
    case reduceMotion, reduceTransparency, buttonShapes, voiceOver, colorFilter, liquidGlass

    var allowedValues: Set<String> {
        switch self {
        case .reduceMotion, .reduceTransparency, .buttonShapes, .voiceOver: return ["on", "off"]
        case .colorFilter: return ["none", "grayscale", "protanopia", "deuteranopia", "tritanopia"]
        case .liquidGlass: return ["clear", "tinted"]
        }
    }

    /// Non-nil when the setting cannot be driven. Liquid Glass: no preference domain/key or AXS symbol could be
    /// identified in the iOS 27 runtime (only UIKit-private view-level tint APIs), so it is refused, not guessed.
    var unsupportedReason: String? {
        self == .liquidGlass
            ? "liquidGlass is not supported: no system preference or accessibility API for the Liquid Glass style was found" : nil
    }
}

/// Builds (lazily, once per SDK+source+compile arguments) and drives the in-simulator accessibility helper. Calls
/// `xcrun simctl spawn <udid> <helper> …`; never a shell; every argv element is validated or from this file.
///
/// Capability model: `axSettings` is available iff the SDK identity has resolved (`prepare`, run by `hello`, resolves
/// it off the cooperative pool and caches the success) and no compile for that SDK failed within `failureTTL`
/// (negative cache). A background compile starts at the first resolving `hello`, so a broken toolchain drops the
/// capability at the next `hello` instead of at the first user action.
public final class AXSettingsHelper: @unchecked Sendable {
    public static let compileTimeout: Duration = .seconds(120)
    public static let spawnTimeout: Duration = .seconds(30)
    public static let failureTTL: Duration = .seconds(60)
    static let xcrun = "/usr/bin/xcrun"

    private struct Build {
        let token: UUID
        let task: Task<URL, any Error>
    }

    private let runner: any CommandRunning
    private let cacheDirectory: URL
    private let source: String
    private let now: @Sendable () -> ContinuousClock.Instant
    private let lock = NSLock()
    private var inFlight: [String: Build] = [:]
    private var failures: [String: (error: AXSettingsError, at: ContinuousClock.Instant)] = [:]
    private let sdkResolver: SDKResolver
    private var background: Task<Void, Never>?
    /// Tests only, set before any call: runs in `ensureBuilt` just before it takes `lock`, to hold a caller there.
    var beforeBuildLock: (@Sendable () async -> Void)?

    public init(
        runner: any CommandRunning, cacheDirectory: URL, source: String = AXSettingsSource.text,
        now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }
    ) {
        self.sdkResolver = SDKResolver(runner: runner)
        self.runner = runner
        self.cacheDirectory = cacheDirectory
        self.source = source
        self.now = now
    }

    /// `PERCOLATOR_SIM_AX_CACHE` (absolute path) replaces the per-user cache dir; tests only (the daemon launches the
    /// worker with an empty environment).
    public static let cacheOverrideVariable = "PERCOLATOR_SIM_AX_CACHE"

    /// Production wiring: real runner, per-user cache dir `~/Library/Caches/Percolator/sim-ax-settings`.
    public static func live(
        developerDir: @escaping @Sendable () -> String = DeveloperDirectory.shared,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> AXSettingsHelper {
        AXSettingsHelper(runner: ProcessCommandRunner(developerDir: developerDir), cacheDirectory: liveCacheDirectory(environment))
    }

    static func liveCacheDirectory(_ environment: [String: String]) -> URL {
        if let override = environment[cacheOverrideVariable], override.hasPrefix("/") {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Caches/Percolator/sim-ax-settings", isDirectory: true)
    }

    // MARK: Capability

    /// Why the capability is unavailable, nil when it is available.
    func unavailableReason() -> String? {
        lock.withLock { reasonLocked() }
    }

    private func reasonLocked() -> String? {
        let resolution = sdkResolver.state
        guard let sdk = resolution.sdk else { return resolution.error ?? "iphonesimulator SDK not resolved" }
        if let failure = activeFailure(key: cacheKey(for: sdk)) { return failure.description }
        return nil
    }

    /// Reported by `hello` only when the SDK identity resolved and no recent compile failed.
    public var capabilityProbe: CapabilityProbe {
        CapabilityProbe(name: "axSettings") { [self] _ in unavailableReason() == nil }
    }

    /// `hello` hook: resolve the SDK (cached), start the background compile; never waits for the compile.
    func prepare() async {
        guard let sdk = try? await resolveSDK() else { return }
        let task = Task { _ = try? await self.ensureBuilt(sdk: sdk) }
        lock.withLock { background = task }
    }

    /// Awaits the most recent background compile (tests).
    func settleBackground() async {
        await lock.withLock { background }?.value
    }

    func reasons() -> [String: String] {
        unavailableReason().map { ["reason.axSettings": $0] } ?? [:]
    }

    /// The SDK identity: resolved once and cached on success (concurrent callers share one resolution); failures are
    /// not cached, the next call tries again.
    public func resolveSDK() async throws -> SDKIdentity { try await sdkResolver.resolve() }

    /// Caller holds `lock`. Expired entries are dropped.
    private func activeFailure(key: String) -> AXSettingsError? {
        guard let entry = failures[key] else { return nil }
        if now() - entry.at >= Self.failureTTL { failures[key] = nil; return nil }
        return entry.error
    }

    // MARK: Build

    static func compileArguments(sdk: SDKIdentity, source: URL, output: URL) -> [String] {
        ["--sdk", "iphonesimulator", "clang", "-arch", "arm64", "-arch", "x86_64", "-mios-simulator-version-min=15.0",
         "-isysroot", sdk.path, "-fobjc-arc", "-Os", "-framework", "Foundation", "-o", output.path, source.path]
    }

    /// Source + SDK identity + the compile arguments (with fixed placeholders for the per-build temp paths).
    func cacheKey(for sdk: SDKIdentity) -> String {
        let arguments = Self.compileArguments(sdk: sdk, source: URL(fileURLWithPath: "/SOURCE"), output: URL(fileURLWithPath: "/OUTPUT"))
        let material = [source, sdk.identity, arguments.joined(separator: "\u{1}")].joined(separator: "\0")
        return SHA256.hash(data: Data(material.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    func helperURL(for sdk: SDKIdentity) -> URL {
        cacheDirectory.appendingPathComponent("sim-ax-settings-\(cacheKey(for: sdk).prefix(24))")
    }

    /// The compiled helper for `sdk`: trusted cache hit, a recent failure rethrown, or one compile (concurrent
    /// callers share it).
    public func ensureBuilt(sdk: SDKIdentity) async throws -> URL {
        let url = helperURL(for: sdk)
        if cacheHit(url) { return url }
        let key = cacheKey(for: sdk)
        await beforeBuildLock?()
        let task: Task<URL, any Error> = try lock.withLock {
            if let failure = activeFailure(key: key) { throw failure }
            if let existing = inFlight[key] { return existing.task }
            // Another caller's build may have finished since the check above (it clears `inFlight` once the file is in place).
            if cacheHit(url) { return Task { url } }
            let token = UUID()
            let created = Task { try await self.runBuild(key: key, token: token, sdk: sdk, into: url) }
            inFlight[key] = Build(token: token, task: created)
            return created
        }
        return try await task.value
    }

    /// Records the outcome and clears `inFlight` only when it is still this build.
    private func runBuild(key: String, token: UUID, sdk: SDKIdentity, into url: URL) async throws -> URL {
        do {
            let built = try await build(sdk: sdk, into: url)
            lock.withLock { failures[key] = nil; clear(key, token) }
            return built
        } catch {
            let failure = (error as? AXSettingsError) ?? AXSettingsError("helper compile failed: \(error)")
            lock.withLock { failures[key] = (failure, now()); clear(key, token) }
            throw failure
        }
    }

    /// Caller holds `lock`.
    private func clear(_ key: String, _ token: UUID) {
        if inFlight[key]?.token == token { inFlight[key] = nil }
    }

    /// Cache hit = a non-empty regular file (not a symlink) we own, executable, not group/world-writable, in a cache
    /// directory that is (re-)forced to 0700.
    private func cacheHit(_ url: URL) -> Bool {
        var directory = stat()
        guard lstat(cacheDirectory.path, &directory) == 0, (directory.st_mode & S_IFMT) == S_IFDIR,
              directory.st_uid == geteuid(), chmod(cacheDirectory.path, 0o700) == 0 else { return false }
        var file = stat()
        guard lstat(url.path, &file) == 0 else { return false }
        return (file.st_mode & S_IFMT) == S_IFREG && file.st_uid == geteuid() && (file.st_mode & 0o022) == 0
            && (file.st_mode & 0o100) != 0 && file.st_size > 0
    }

    private func build(sdk: SDKIdentity, into url: URL) async throws -> URL {
        try prepareCacheDirectory()
        let token = UUID().uuidString
        let tempSource = cacheDirectory.appendingPathComponent(".build-\(token).m")
        let tempBinary = cacheDirectory.appendingPathComponent(".build-\(token).bin")
        defer {
            try? FileManager.default.removeItem(at: tempSource)
            try? FileManager.default.removeItem(at: tempBinary)
        }
        do {
            try Data(source.utf8).write(to: tempSource)
        } catch {
            throw AXSettingsError("cannot write helper source: \(error.localizedDescription)")
        }
        let result: CommandResult
        do {
            result = try await runner.run(Self.xcrun, Self.compileArguments(sdk: sdk, source: tempSource, output: tempBinary),
                                          timeout: Self.compileTimeout)
        } catch {
            throw AXSettingsError("helper compile failed: \(error)")
        }
        guard result.status == 0 else {
            throw AXSettingsError("helper compile failed (exit \(result.status)): \(Self.excerpt(result.stderr))")
        }
        guard FileManager.default.fileExists(atPath: tempBinary.path) else {
            throw AXSettingsError("helper compile produced no binary")
        }
        // An untrusted entry at the final name (wrong type/owner/mode) is replaced, never reused.
        var existing = stat()
        if lstat(url.path, &existing) == 0, (existing.st_mode & S_IFMT) != S_IFDIR { unlink(url.path) }
        guard chmod(tempBinary.path, 0o755) == 0, rename(tempBinary.path, url.path) == 0 else {
            throw AXSettingsError("cannot install helper: \(String(cString: strerror(errno)))")
        }
        return url
    }

    private func prepareCacheDirectory() throws {
        do {
            try FileManager.default.createDirectory(
                at: cacheDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cacheDirectory.path)
        } catch {
            throw AXSettingsError("cannot create helper cache: \(error.localizedDescription)")
        }
        sweepStaleBuilds()
    }

    /// Removes `.build-*` temp files older than `compileTimeout`: left by a worker killed mid-compile (its `defer` never
    /// ran). A younger one may belong to another worker's compile still running, so it is kept.
    func sweepStaleBuilds(now: Date = Date()) {
        let manager = FileManager.default
        guard let names = try? manager.contentsOfDirectory(atPath: cacheDirectory.path) else { return }
        for name in names where name.hasPrefix(".build-") {
            let path = cacheDirectory.appendingPathComponent(name).path
            var info = stat()
            guard lstat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_uid == geteuid() else { continue }
            let modified = Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec))
            if now.timeIntervalSince(modified) > Self.compileTimeout.seconds { unlink(path) }
        }
    }

    static func excerpt(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.count > 400 ? String(trimmed.prefix(400)) + "…" : (trimmed.isEmpty ? "no output" : trimmed)
    }

    // MARK: Operations

    public func set(udid: String, key: String, value: String) async throws -> [String: String] {
        let key = try Self.validated(key: key, value: value)
        let result = try await run(udid: udid, ["set", key.rawValue, value])
        guard result[key.rawValue] == value else {
            throw AXSettingsError("setting did not apply: \(key.rawValue) is \(result[key.rawValue] ?? "unreported"), expected \(value)")
        }
        return result
    }

    public func get(udid: String, key: String) async throws -> [String: String] {
        let key = try Self.validated(key: key, value: nil)
        return try await run(udid: udid, ["get", key.rawValue])
    }

    public func status(udid: String) async throws -> [String: String] {
        try await run(udid: udid, ["status"])
    }

    static func validated(key rawKey: String, value: String?) throws -> AXSettingsKey {
        guard let key = AXSettingsKey(rawValue: rawKey) else { throw AXSettingsError("unknown setting") }
        if let reason = key.unsupportedReason { throw AXSettingsError(reason) }
        if let value, !key.allowedValues.contains(value) {
            throw AXSettingsError("invalid value for \(key.rawValue): expected \(key.allowedValues.sorted().joined(separator: "|"))")
        }
        return key
    }

    static func isUDID(_ text: String) -> Bool {
        UUID(uuidString: text) != nil && text.count == 36
    }

    /// `xcrun simctl spawn <udid> <helper> <command…>` (helper built first); stdout `key=value` lines.
    func run(udid: String, _ command: [String], timeout: Duration = AXSettingsHelper.spawnTimeout) async throws -> [String: String] {
        guard Self.isUDID(udid) else { throw AXSettingsError("invalid simulator udid") }
        let sdk = try await resolveSDK()
        let helper = try await ensureBuilt(sdk: sdk)
        let result: CommandResult
        do {
            result = try await runner.run(Self.xcrun, ["simctl", "spawn", udid, helper.path] + command, timeout: timeout)
        } catch {
            throw AXSettingsError("accessibility helper failed: \(error)")
        }
        guard result.status == 0 else {
            throw AXSettingsError("accessibility helper failed (exit \(result.status)): \(Self.excerpt(result.stderr))")
        }
        return Self.parse(result.stdout)
    }

    static func parse(_ output: String) -> [String: String] {
        var values: [String: String] = [:]
        for line in output.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "=", maxSplits: 1)
            if parts.count == 2 { values[String(parts[0])] = String(parts[1]) }
        }
        return values
    }
}

extension WorkerOpTable {
    /// Registers `axSet {key,value}`, `axGet {key}`, `axStatus` and the `axSettings` capability probe.
    public func withAXSettings(_ helper: AXSettingsHelper) -> WorkerOpTable {
        registering("axSet") { request in
            await Self.reply(request) { try await helper.set(udid: request.udid, key: request.args["key"] ?? "", value: request.args["value"] ?? "") }
        }
        .registering("axGet") { request in
            await Self.reply(request) { try await helper.get(udid: request.udid, key: request.args["key"] ?? "") }
        }
        .registering("axStatus") { request in
            await Self.reply(request) { try await helper.status(udid: request.udid) }
        }
        .probing(helper.capabilityProbe)
        .hooking(prepare: { await helper.prepare() }, reasons: { helper.reasons() })
    }

    private static func reply(_ request: WorkerRequest, _ body: () async throws -> [String: String]) async -> WorkerReply {
        do {
            return .success(request.id, try await body())
        } catch let error as AXSettingsError {
            return .failure(request.id, error.description)
        } catch {
            return .failure(request.id, "\(error)")
        }
    }
}
