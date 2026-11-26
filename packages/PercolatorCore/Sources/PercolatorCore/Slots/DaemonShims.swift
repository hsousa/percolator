import Foundation
import os
import Slots
import Synchronization

/// Finds the `xcslot` CLI next to `percolatord` (`BundledExecutable`). nil (e.g. `swift test`, which doesn't build the
/// other package's product) → the daemon installs no shims.
enum XcslotHelper {
    static let name = "xcslot"

    /// Resolved once per process.
    static let url: URL? = BundledExecutable.locate(name)
}

/// Keeps the daemon's `xcodebuild`/`swift`/`xcrun` shims (`<home>/xcslot/shims`) in step with `xcslot.shims` and puts their
/// directory first on PATH of every agent/terminal launch environment.
final class DaemonShims: Sendable {
    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "slots")
    static let fallbackPath = "/usr/bin:/bin:/usr/sbin:/sbin"

    let directory: URL
    /// The zsh startup wrapper (`ZshWrapper`); default = `zsh` beside `directory` (`PercolatorPaths.xcslotZsh`).
    let zshDirectory: URL
    let binary: URL?
    private let logged = Mutex<Set<String>>([])

    init(directory: URL, zshDirectory: URL? = nil, binary: URL?) {
        self.directory = directory
        self.zshDirectory = zshDirectory ?? directory.deletingLastPathComponent().appending(path: "zsh", directoryHint: .isDirectory)
        self.binary = binary
    }

    /// Enabled with a binary: (re)install the shims and the zsh wrapper, then PATH = directory + the rest (deduped) and
    /// `ZDOTDIR` = the wrapper (`ZshWrapper.activating`). Shims install failure → env unchanged but for the wrapper
    /// variables cleared (`ZshWrapper.deactivating`); wrapper install failure → shimmed PATH, wrapper variables cleared
    /// (each logged once per distinct error). Disabled or no binary: shims removed (best effort), wrapper files kept
    /// (running shells still point `ZDOTDIR` at them; pass-throughs without `PERCOLATOR_SHIMS_DIR`), wrapper variables
    /// cleared.
    func apply(to environment: [String: String], enabled: Bool) -> [String: String] {
        let wrapper = zshDirectory.path
        guard enabled, let binary else {
            do { _ = try ShimInstaller.uninstall(from: directory) } catch { logOnce("uninstall", error) }
            return ZshWrapper.deactivating(environment, wrapper: wrapper)
        }
        // realpath(3), not `resolvingSymlinksInPath` (which turns `/private/tmp/…` into `/tmp/…`).
        let xcslot = realpath(binary.path, nil).map { resolved in
            defer { free(resolved) }
            return String(cString: resolved)
        } ?? binary.path
        do {
            _ = try ShimInstaller.install(into: directory, xcslot: xcslot)
        } catch {
            logOnce("install", error)
            return ZshWrapper.deactivating(environment, wrapper: wrapper)
        }
        var copy = environment
        copy["PATH"] = Self.prepending(directory.path, to: environment["PATH"])
        do {
            try ZshWrapper.install(into: zshDirectory)
        } catch {
            logOnce("zsh install", error)
            return ZshWrapper.deactivating(copy, wrapper: wrapper)
        }
        return ZshWrapper.activating(copy, wrapper: wrapper, shims: directory.path)
    }

    static func prepending(_ directory: String, to path: String?) -> String {
        guard let path else { return directory + ":" + fallbackPath }
        let rest = path.split(separator: ":", omittingEmptySubsequences: false).filter { $0 != directory }
        return ([directory] + rest.map(String.init)).joined(separator: ":")
    }

    private func logOnce(_ action: String, _ error: any Error) {
        let key = "\(action): \(error)"
        guard logged.withLock({ $0.insert(key).inserted }) else { return }
        Self.logger.error("xcslot shims \(key, privacy: .public)")
    }
}
