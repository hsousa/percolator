import Foundation

/// The daemon's display version (#1243): compatibility is the protocol window (ADR 0036), never this string.
public enum PercolatorCoreVersion {
    /// The enclosing app's `CFBundleShortVersionString` when `percolatord` runs from its `Contents/Helpers`; "dev" otherwise
    /// (`swift run`, package tests). Release steps write only `MARKETING_VERSION`.
    public static let current = resolve(executableDirectory: ExecutableLocation.directory())

    static let outsideApp = "dev"

    /// `executableDirectory` = `<App>.app/Contents/Helpers` → `Contents/Info.plist`'s short version; anything else, or no
    /// non-empty short version there, → "dev".
    static func resolve(executableDirectory: URL?) -> String {
        guard let executableDirectory, executableDirectory.lastPathComponent == "Helpers" else { return outsideApp }
        let contents = executableDirectory.deletingLastPathComponent()
        guard contents.lastPathComponent == "Contents",
              let data = try? Data(contentsOf: contents.appending(path: "Info.plist")),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let version = plist["CFBundleShortVersionString"] as? String, !version.isEmpty
        else { return outsideApp }
        return version
    }
}
