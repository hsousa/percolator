import Darwin
import Foundation
import Security

/// The installed app's `percolatord`, for a daemon launchd started from another copy of the app (#1611). launchd resolves
/// the LaunchAgent's program by bundle id at every start, so it may pick an update's unpacked copy (deleted later, which
/// breaks the browser host's check of the daemon's code) or an exported build. Such a daemon replaces itself with the
/// installed one before it opens anything: same process, same launchd job.
public enum InstalledDaemon {
    /// Runs the installed daemon in this process's place when this one is another copy; returns when there is nothing to
    /// switch to or the switch failed (the daemon then runs on, and its welcome may say stale: `ExecutableHealth`).
    /// First thing in `main`: `execv` keeps open files and ignored signals.
    public static func switchIfNeeded(launchAgent: Bool) {
        _ = startedAs
        guard let path = ExecutableLocation.path() else { return }
        switchTo(target(path: path, launchAgent: startedByLaunchd(launchAgent: launchAgent)), arguments: CommandLine.arguments)
    }

    static func switchTo(_ target: URL?, arguments: [String], exec: (String, [String]) -> Void = InstalledDaemon.exec) {
        guard let target else { return }
        FileHandle.standardError.write(Data("percolatord: running the installed daemon at \(target.path)\n".utf8))
        exec(target.path, arguments)
    }

    /// The daemon to run instead of the one at `path`; nil when `path` is in an Applications folder already, launchd
    /// didn't start it, or no Applications folder has the same app (name and bundle id, so Debug never runs Release's;
    /// `AppBuild.replaces`) with a daemon `isTrusted` accepts.
    static func target(
        path: String?, launchAgent: Bool, applicationFolders: [URL] = InstalledDaemon.applicationFolders,
        isTrusted: (URL) -> Bool = InstalledDaemon.hasOwnSignature
    ) -> URL? {
        guard launchAgent, let path, !path.isEmpty else { return nil }
        let executable = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        // <App>.app/Contents/Helpers/percolatord
        let app = executable.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        guard app.pathExtension == "app", let own = AppBuild(app: app) else { return nil }
        let folders = applicationFolders.map { $0.resolvingSymlinksInPath() }
        func isInstalled(_ url: URL) -> Bool { folders.contains { url.path.hasPrefix($0.path + "/") } }
        guard !isInstalled(executable) else { return nil }
        let unpacked = ExecutableHealth.isInUpdaterCache(executable.path)
        return folders.lazy
            .map { $0.appending(path: app.lastPathComponent, directoryHint: .isDirectory) }
            .filter { AppBuild(app: $0).map { $0.replaces(own, unpackedByUpdater: unpacked) } ?? false }
            .map { $0.appending(path: "Contents/Helpers/\(executable.lastPathComponent)").resolvingSymlinksInPath() }
            // A link to a copy elsewhere would switch to itself forever.
            .filter(isInstalled)
            .first { FileManager.default.isExecutableFile(atPath: $0.path) && isTrusted($0) }
    }

    /// `/Applications`, then the person's own.
    static var applicationFolders: [URL] {
        [URL(fileURLWithPath: "/Applications", isDirectory: true), URL.homeDirectory.appending(path: "Applications", directoryHint: .isDirectory)]
    }

    /// Whether launchd runs this process as the app's LaunchAgent: a daemon run by hand stays the one that was run.
    static func startedByLaunchd(launchAgent: Bool) -> Bool {
        LaunchdSelfRestart.target(environment: ProcessInfo.processInfo.environment, parentPID: getppid(), uid: getuid(), launchAgent: launchAgent) != nil
    }

    /// Whether the file's signature is intact and meets this process's own designated requirement: same identifier and
    /// team (an ad hoc build: only the very same code).
    static func hasOwnSignature(_ url: URL) -> Bool {
        var own: SecCode?
        var ownStatic: SecStaticCode?
        var requirement: SecRequirement?
        guard SecCodeCopySelf([], &own) == errSecSuccess, let own,
              SecCodeCopyStaticCode(own, [], &ownStatic) == errSecSuccess, let ownStatic,
              SecCodeCopyDesignatedRequirement(ownStatic, [], &requirement) == errSecSuccess, let requirement
        else { return false }
        var candidate: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &candidate) == errSecSuccess, let candidate else { return false }
        return SecStaticCodeCheckValidity(candidate, SecCSFlags(rawValue: kSecCSStrictValidate), requirement) == errSecSuccess
    }

    /// The file this process started from. Read first in `main` (`switchIfNeeded`), before an update can replace it.
    static let startedAs = ExecutableLocation.path().flatMap(FileIdentity.init(path:))

    /// Whether an installed daemon's file is another one than it started from: an update replaced the app under it, so it
    /// runs the old code, also when both builds say the same version (betas). Only in an Applications folder: Xcode
    /// replaces its products at every build.
    static func wasReplaced(path: String, startedAs: FileIdentity?, applicationFolders: [URL] = InstalledDaemon.applicationFolders) -> Bool {
        guard let startedAs, let now = FileIdentity(path: path) else { return false }
        let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        return now != startedAs && applicationFolders.contains { resolved.hasPrefix($0.resolvingSymlinksInPath().path + "/") }
    }

    /// `execv`; returns only when it failed.
    static func exec(_ path: String, _ arguments: [String]) {
        var argv: [UnsafeMutablePointer<CChar>?] = arguments.map { strdup($0) }
        argv.append(nil)
        execv(path, argv)
        let reason = String(cString: strerror(errno))
        argv.forEach { free($0) }
        FileHandle.standardError.write(Data("percolatord: can't run \(path): \(reason)\n".utf8))
    }
}

/// An app's identity and build number, read from the file: `Bundle` caches a bundle by path, and an update replaces it there.
private struct AppBuild {
    let identifier: String
    /// `CFBundleVersion` when it is a plain number, as Percolator's builds are.
    let number: Int?

    init?(app: URL) {
        guard let data = try? Data(contentsOf: app.appending(path: "Contents/Info.plist")),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let identifier = info["CFBundleIdentifier"] as? String
        else { return nil }
        self.identifier = identifier
        number = (info["CFBundleVersion"] as? String).flatMap { Int($0) }
    }

    /// Whether this installed app's daemon runs instead of `other`'s: never an older (or unknown) build, whose daemon would
    /// be too old for the newer app that was opened (restarted forever) and for the state it wrote. The updater's copy
    /// always gives way: it isn't installed yet, and the app still running is the installed one.
    func replaces(_ other: AppBuild, unpackedByUpdater: Bool) -> Bool {
        guard identifier == other.identifier else { return false }
        if unpackedByUpdater { return true }
        guard let number, let otherNumber = other.number else { return false }
        return number >= otherNumber
    }
}

/// Which file a path names: another one after a replacement, even with the same content.
struct FileIdentity: Equatable, Sendable {
    let device: dev_t
    let inode: ino_t

    /// Nil when there is no file.
    init?(path: String) {
        var info = stat()
        guard stat(path, &info) == 0 else { return nil }
        device = info.st_dev
        inode = info.st_ino
    }
}
