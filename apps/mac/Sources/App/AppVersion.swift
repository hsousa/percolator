import Foundation

/// This app's marketing version and build, as the version-mismatch banner names them.
struct AppVersion: Equatable, Sendable {
    /// `CFBundleShortVersionString`, "?" if missing.
    var short: String
    /// `CFBundleVersion`, "?" if missing.
    var build: String

    var display: String { "\(short) (\(build))" }

    init(short: String, build: String) {
        self.short = short
        self.build = build
    }

    /// From an Info.plist dictionary; a missing or non-string key reads "?".
    init(info: [String: Any]?) {
        short = info?["CFBundleShortVersionString"] as? String ?? "?"
        build = info?["CFBundleVersion"] as? String ?? "?"
    }

    static func main(_ bundle: Bundle = .main) -> AppVersion {
        AppVersion(info: bundle.infoDictionary)
    }
}
