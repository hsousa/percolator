import Foundation

/// This app's marketing version and build: the Mac version-mismatch banner and iOS Settings show it.
public struct AppVersion: Equatable, Sendable {
    /// `CFBundleShortVersionString`, "?" if missing.
    public var short: String
    /// `CFBundleVersion`, "?" if missing.
    public var build: String

    public var display: String { "\(short) (\(build))" }

    public init(short: String, build: String) {
        self.short = short
        self.build = build
    }

    /// From an Info.plist dictionary; a missing or non-string key reads "?".
    public init(info: [String: Any]?) {
        short = info?["CFBundleShortVersionString"] as? String ?? "?"
        build = info?["CFBundleVersion"] as? String ?? "?"
    }

    public static func main(_ bundle: Bundle = .main) -> AppVersion {
        AppVersion(info: bundle.infoDictionary)
    }
}
