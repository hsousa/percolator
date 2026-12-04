import Darwin
import Foundation

/// Where the running executable lives (`_NSGetExecutablePath`, symlinks resolved): `Contents/Helpers` for the app's
/// embedded `percolatord`. Not `Bundle.main`, which inside an app's `Contents/Helpers` may be the app.
public enum ExecutableLocation {
    public static func directory() -> URL? {
        guard let path = path() else { return nil }
        return URL(fileURLWithPath: path).resolvingSymlinksInPath().deletingLastPathComponent()
    }

    /// The path the running executable was started from (as launched, symlinks unresolved): still this path after the
    /// file is deleted.
    static func path() -> String? {
        var size: UInt32 = 0
        _ = _NSGetExecutablePath(nil, &size)
        var buffer = [CChar](repeating: 0, count: Int(size) + 1)
        guard _NSGetExecutablePath(&buffer, &size) == 0 else { return nil }
        return String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }
}

/// Whether the running daemon's executable is no longer the installed one (#1259): launchd resolves the LaunchAgent's
/// program by bundle id, so during an update it can start the updater's unpacked copy, which the updater then deletes.
/// Such a daemon keeps the old code and breaks what checks its code on disk (the browser host's peer signature), so its
/// local welcome says so (`Welcome.staleExecutable`) and the app restarts it.
enum ExecutableHealth {
    /// The path component of Sparkle's per-app cache folder holding unpacked updates (`…/org.sparkle-project.Sparkle/Installation/…`).
    static let updaterCacheComponent = "org.sparkle-project.Sparkle"

    /// Stale = it lives inside the updater's cache, or it ran from inside an app (`<App>.app/Contents/…`, the form launchd
    /// runs and restarts) and the file is gone. A deleted `swift run` build is never stale: nothing would start it again
    /// after a restart. An unknown path is never stale.
    static func isStale(path: String?, exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> Bool {
        guard let path, !path.isEmpty else { return false }
        let components = path.split(separator: "/")
        if components.contains(where: { $0 == updaterCacheComponent }) { return true }
        let insideApp = zip(components, components.dropFirst()).contains { $0.hasSuffix(".app") && $1 == "Contents" }
        return insideApp && !exists(path)
    }

    static func runningIsStale() -> Bool { isStale(path: ExecutableLocation.path()) }
}

/// Finds an executable shipped next to `percolatord` (`PTYSpawnHelper`, `XcslotHelper`, `McpServerSetup`): next to the running executable,
/// then next to the image holding this code, or, when that image is inside an `.xctest` bundle (package tests), next to
/// the bundle.
enum BundledExecutable {
    static func locate(_ name: String, in directories: [URL] = candidateDirectories()) -> URL? {
        directories.lazy.map { $0.appending(path: name) }.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    /// - Parameter besideTestBundle: false leaves the `.xctest`'s folder out.
    static func candidateDirectories(besideTestBundle: Bool = true) -> [URL] {
        var directories: [URL] = []
        if let executable = ExecutableLocation.directory() { directories.append(executable) }
        var info = Dl_info()
        if dladdr(#dsohandle, &info) != 0, let path = info.dli_fname {
            let image = URL(fileURLWithPath: String(cString: path)).resolvingSymlinksInPath()
            directories.append(image.deletingLastPathComponent())
            if besideTestBundle, let bundle = sequence(first: image, next: { $0.path == "/" ? nil : $0.deletingLastPathComponent() }).first(where: { $0.pathExtension == "xctest" }) {
                directories.append(bundle.deletingLastPathComponent())
            }
        }
        return directories
    }
}
