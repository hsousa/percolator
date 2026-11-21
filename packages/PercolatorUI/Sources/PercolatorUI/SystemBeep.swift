#if os(macOS)
import AppKit

/// THE app beep (#883): `NSSound.beep()` unless a test bundle is loaded, so unit-test runs (SwiftPM and app-hosted)
/// play no sound. AppKit's own `NSBeep` (an unhandled key) doesn't come through here: tests consume the keys they send.
public enum SystemBeep {
    /// Whether this process runs tests: read at each beep (rare), so one before a test bundle loads never latches it.
    public static var isSilent: Bool {
        isTestProcess(
            environment: ProcessInfo.processInfo.environment,
            bundlePaths: (Bundle.allBundles + Bundle.allFrameworks).map(\.bundlePath))
    }

    /// An app-hosted run (XCTest's configuration set at launch, like `LaunchOptions.isUnitTesting`), a test bundle, or a
    /// test framework (`swift test` loads its `.xctest` without listing it as a bundle).
    static func isTestProcess(environment: [String: String], bundlePaths: [String]) -> Bool {
        if !(environment["XCTestConfigurationFilePath"] ?? "").isEmpty { return true }
        return bundlePaths.contains { path in
            let url = URL(fileURLWithPath: path)
            return url.pathExtension == "xctest" || ["XCTest.framework", "Testing.framework"].contains(url.lastPathComponent)
        }
    }

    public static func play() {
        if !isSilent { NSSound.beep() }
    }
}
#endif
