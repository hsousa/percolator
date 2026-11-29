import Foundation
import os
import SlotsClient

/// Finds the `xcslot` CLI next to `percolatord` (`BundledExecutable`), never beside a test bundle: a test's daemon runs
/// one only when it passes it (`Daemon(xcslotBinary:)`; the manifest builds it there). nil → no queue, timelines,
/// private simulators, Xcode list, VM images or shims.
enum XcslotHelper {
    static let name = "xcslot"

    /// Resolved once per process.
    static let url: URL? = BundledExecutable.locate(name, in: BundledExecutable.candidateDirectories(besideTestBundle: false))
}

/// Keeps the daemon's `xcodebuild`/`swift`/`xcrun` shims (`<home>/xcslot/shims`) in step with `xcslot.shims`, through
/// `xcslot shims` (ADR 0030: xcslot writes them), and puts their directory first on PATH of every agent/terminal launch
/// environment.
actor DaemonShims {
    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "slots")
    static let fallbackPath = "/usr/bin:/bin:/usr/sbin:/sbin"

    /// Stamping and the wrapper writes block: on a queue of its own, never the cooperative pool.
    private let queue = DispatchSerialQueue(label: "dev.percolator.daemon.shims")
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    nonisolated let directory: URL
    /// The zsh startup wrapper (`ZshWrapper`); default = `zsh` beside `directory` (`PercolatorPaths.xcslotZsh`).
    nonisolated let zshDirectory: URL
    /// nil (no bundled `xcslot`) installs nothing.
    private let control: (any ShimsControl)?
    private var logged: Set<String> = []
    /// What the last run left, for as long as every file in the directory keeps its `Stamp`: no further `xcslot` is
    /// spawned. Transient failures are never remembered.
    private var settled: Settled?
    /// The install or uninstall under way: callers wanting the same one share it, the other kind runs after it.
    private var pending: (id: Int, enabled: Bool, task: Task<Bool, Never>)?
    private var runs = 0

    private struct Settled {
        var enabled: Bool
        /// false = `xcslot` refused the install (`foreignFile`).
        var done: Bool
        var files: [String: Stamp]
    }

    private struct Stamp: Equatable {
        var modified: Date?
        var inode: Int?
        var size: Int?
        var mode: Int?
    }

    init(directory: URL, zshDirectory: URL? = nil, control: (any ShimsControl)?) {
        self.directory = directory
        self.zshDirectory = zshDirectory ?? directory.deletingLastPathComponent().appending(path: "zsh", directoryHint: .isDirectory)
        self.control = control
    }

    /// Enabled with an `xcslot`: (re)install the shims and the zsh wrapper, then PATH = directory + the rest (deduped)
    /// and `ZDOTDIR` = the wrapper (`ZshWrapper.activating`). Shims install failure → env unchanged but for the wrapper
    /// variables cleared (`ZshWrapper.deactivating`); wrapper install failure → shimmed PATH, wrapper variables cleared
    /// (each logged once per distinct error). Disabled: shims removed (best effort); disabled or no `xcslot`: wrapper
    /// files kept (running shells still point `ZDOTDIR` at them; pass-throughs without `PERCOLATOR_SHIMS_DIR`), wrapper
    /// variables cleared.
    func apply(to environment: [String: String], enabled: Bool) async -> [String: String] {
        guard let control, await sync(enabled, control), enabled else {
            return ZshWrapper.deactivating(environment, wrapper: zshDirectory.path)
        }
        return activating(environment)
    }

    /// `apply` that never waits for `xcslot` (startup and a hello): the shimmed environment only when the shims are
    /// known to be in place, else unshimmed while the install or uninstall runs behind.
    func applyKnown(to environment: [String: String], enabled: Bool) -> [String: String] {
        let unshimmed = ZshWrapper.deactivating(environment, wrapper: zshDirectory.path)
        guard let control else { return unshimmed }
        guard pending == nil, let done = known(enabled) else {
            _ = start(enabled, control)
            return unshimmed
        }
        return done && enabled ? activating(environment) : unshimmed
    }

    private func activating(_ environment: [String: String]) -> [String: String] {
        let wrapper = zshDirectory.path
        var copy = environment
        copy["PATH"] = Self.prepending(directory.path, to: environment["PATH"])
        do {
            try ZshWrapper.install(into: zshDirectory)
        } catch {
            logOnce("zsh install: \(error)")
            return ZshWrapper.deactivating(copy, wrapper: wrapper)
        }
        return ZshWrapper.activating(copy, wrapper: wrapper, shims: directory.path)
    }

    static func prepending(_ directory: String, to path: String?) -> String {
        guard let path else { return directory + ":" + fallbackPath }
        let rest = path.split(separator: ":", omittingEmptySubsequences: false).filter { $0 != directory }
        return ([directory] + rest.map(String.init)).joined(separator: ":")
    }

    /// Brings the directory in step; true = done.
    private func sync(_ enabled: Bool, _ control: any ShimsControl) async -> Bool {
        if pending == nil, let done = known(enabled) { return done }
        return await start(enabled, control).value
    }

    private func start(_ enabled: Bool, _ control: any ShimsControl) -> Task<Bool, Never> {
        if let pending, pending.enabled == enabled { return pending.task }
        let previous = pending?.task
        runs += 1
        let id = runs
        let task = Task {
            _ = await previous?.value
            let done: Bool
            if let known = known(enabled) {
                done = known
            } else {
                done = enabled ? await install(control) : await uninstall(control)
            }
            if pending?.id == id { pending = nil }
            return done
        }
        pending = (id, enabled, task)
        return task
    }

    /// The answer without asking `xcslot`; nil = ask.
    private func known(_ enabled: Bool) -> Bool? {
        // No directory, nothing to remove.
        if !enabled, !FileManager.default.fileExists(atPath: directory.path) { return true }
        guard let settled, settled.enabled == enabled, settled.files == snapshot() else { return nil }
        return settled.done
    }

    private func remember(enabled: Bool, done: Bool) {
        settled = snapshot().map { Settled(enabled: enabled, done: done, files: $0) }
    }

    private func install(_ control: any ShimsControl) async -> Bool {
        settled = nil
        let output = await control.run(.install(directory: directory))
        switch Self.reply(output, kind: SlotsShims.kind, as: SlotsShims.self) {
        case .success(let document) where !document.shims.isEmpty:
            // One that can't be read back: nothing is remembered, the next launch asks again.
            if document.shims.allSatisfy({ Self.stamp($0.path) != nil }) { remember(enabled: true, done: true) }
            return true
        case .success:
            logOnce("install: xcslot named no shims")
        case .failure(let problem):
            // A foreign file stays refused until something in the directory changes.
            if problem.code == .foreignFile { remember(enabled: true, done: false) }
            logOnce("install: \(problem.message)")
        }
        return false
    }

    private func uninstall(_ control: any ShimsControl) async -> Bool {
        settled = nil
        let output = await control.run(.uninstall(directory: directory))
        if case .failure(let problem) = Self.reply(output, kind: SlotsShimsRemoved.kind, as: SlotsShimsRemoved.self) {
            logOnce("uninstall: \(problem.message)")
            return false
        }
        // Files that aren't xcslot's keep the directory.
        remember(enabled: false, done: true)
        return true
    }

    /// Every entry of the directory as it is now; nil = unreadable (or no directory).
    private func snapshot() -> [String: Stamp]? {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return nil }
        var files: [String: Stamp] = [:]
        for name in names {
            guard let stamp = Self.stamp(directory.appending(path: name).path) else { return nil }
            files[name] = stamp
        }
        return files
    }

    private struct Problem: Error {
        var message: String
        var code: SlotsQueueError.Code?
    }

    private static func reply<Document: Decodable & Sendable & Equatable>(
        _ output: Data?, kind: String, as: Document.Type
    ) -> Result<Document, Problem> {
        guard let output else { return .failure(Problem(message: "xcslot couldn't be run")) }
        switch SlotsQueueReply<Document>.decode(output, kind: kind) {
        case .value(let document): return .success(document)
        case .error(let error): return .failure(Problem(message: error.message, code: error.code))
        case .unsupported(let api): return .failure(Problem(message: "xcslot answered api \(api)"))
        case .malformed: return .failure(Problem(message: "xcslot's answer was unreadable"))
        }
    }

    private static func stamp(_ path: String) -> Stamp? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path) else { return nil }
        return Stamp(
            modified: attributes[.modificationDate] as? Date, inode: attributes[.systemFileNumber] as? Int,
            size: attributes[.size] as? Int, mode: attributes[.posixPermissions] as? Int)
    }

    private func logOnce(_ problem: String) {
        guard logged.insert(problem).inserted else { return }
        Self.logger.error("xcslot shims \(problem, privacy: .public)")
    }
}
