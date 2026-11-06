import Darwin
import Foundation

/// Finds the bundled browser host (#322): `Contents/Helpers/Percolator Browser Host.app` next to `percolatord`.
enum BrowserHostLocation {
    static let appName = "Percolator Browser Host.app"
    static let executableName = "Percolator Browser Host"

    static func executable(in app: URL) -> URL {
        app.appending(path: "Contents/MacOS").appending(path: executableName)
    }

    /// The app bundle in the first directory that holds one with an executable binary; nil = not installed.
    static func locate(in directories: [URL] = BundledExecutable.candidateDirectories()) -> URL? {
        directories.lazy
            .map { $0.appending(path: appName, directoryHint: .isDirectory) }
            .first { FileManager.default.isExecutableFile(atPath: executable(in: $0).path) }
    }

    /// `CFBundleVersion` + "-" + the executable's mtime in whole seconds: changes on every rebuild, even when the version
    /// doesn't. Read from the files each call (not `Bundle`, which caches its info dictionary). nil when either is missing.
    static func build(of app: URL) -> String? {
        guard let data = try? Data(contentsOf: app.appending(path: "Contents/Info.plist")),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let version = plist["CFBundleVersion"] as? String, !version.isEmpty
        else { return nil }
        var info = stat()
        guard stat(executable(in: app).path, &info) == 0 else { return nil }
        return "\(version)-\(info.st_mtimespec.tv_sec)"
    }

    /// `build(of: app)` per call (one plist read + one stat): `BrowserHostClient`'s `bundledBuild`, so a bundle rebuilt or
    /// updated under a running daemon is seen at the next staleness decision.
    static func buildProvider(of app: URL) -> @Sendable () -> String? {
        { build(of: app) }
    }
}
