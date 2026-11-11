import Foundation
import PercolatorProtocol

/// The directories a provider's CLI was looked for in, as `ProviderInfo.searchedPath` shows them (#457): `PATH` in order,
/// empty entries and repeats dropped, xcslot shim directories (`…/xcslot/shims`, the daemon's own and `xcslot shims
/// install`'s) left out since no CLI lives there, the home directory written `~`.
enum ProviderSearchPath {
    /// What a `notFound` provider reports: nil when a configured binary path was set (nothing was searched), else the
    /// summary of `environment`'s `PATH`.
    static func searched(configured: String?, environment: [String: String]) -> [String]? {
        if let configured, !configured.isEmpty { return nil }
        return summary(path: environment["PATH"])
    }

    /// A CLI not found on a fallback PATH (the login-shell capture failed) is reported as that failure: the fallback's
    /// PATH isn't the person's, so "not found" would mislead.
    /// A configured binary path that doesn't resolve (no `searchedPath`) stays `notFound`: PATH played no part.
    static func naming(_ failure: ShellEnvironment.CaptureFailure?, in info: ProviderInfo) -> ProviderInfo {
        guard info.unavailableKind == .notFound, info.searchedPath != nil, let failure else { return info }
        var named = info
        switch failure {
        case .timedOut: named.unavailableKind = .captureTimedOut
        case .cancelled: return info
        case .launch, .exited, .noMarker, .undecodable: named.unavailableKind = .captureFailed
        }
        return named
    }

    /// A file the CLI can be run from: executable and not a directory (a searchable directory is "executable" too, and
    /// a binary path pasted from the searched list would otherwise pass, then fail at launch).
    static func isRunnableFile(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && !isDirectory.boolValue
            && FileManager.default.isExecutableFile(atPath: path)
    }

    static func summary(path: String?, home: String = NSHomeDirectory()) -> [String] {
        let home = home.count > 1 && home.hasSuffix("/") ? String(home.dropLast()) : home
        var seen: Set<String> = []
        var result: [String] = []
        for part in (path ?? "").split(separator: ":", omittingEmptySubsequences: true) {
            var directory = String(part)
            if directory.count > 1, directory.hasSuffix("/") { directory.removeLast() }
            guard !directory.hasSuffix("/xcslot/shims") else { continue }
            if directory == home {
                directory = "~"
            } else if directory.hasPrefix(home + "/") {
                directory = "~" + directory.dropFirst(home.count)
            }
            if seen.insert(directory).inserted { result.append(directory) }
        }
        return result
    }
}
