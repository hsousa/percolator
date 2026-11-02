import Foundation
import PercolatorProtocol

/// Whether this daemon has Full Disk Access: it can open `TCC.db`, which only FDA grants (opening never prompts).
public struct FullDiskAccessProbe: Sendable {
    public let check: @Sendable () -> Bool

    public init(check: @escaping @Sendable () -> Bool) { self.check = check }

    /// Opens `path` read-only: true when it opens (closed at once), false on any error.
    public static func canOpen(_ path: String) -> Bool {
        let fd = open(path, O_RDONLY | O_CLOEXEC)
        guard fd >= 0 else { return false }
        close(fd)
        return true
    }

    /// Probes `~/Library/Application Support/com.apple.TCC/TCC.db` of the real user (`NSHomeDirectory()`, which follows an
    /// overridden `HOME`; UI-test daemons set one but also the override below). A DEBUG daemon probes
    /// `PERCOLATOR_FULL_DISK_ACCESS_PROBE` instead when set (UI tests: a file they chmod; Release ignores it).
    public static func system(
        environment: [String: String] = ProcessInfo.processInfo.environment, debug: Bool = PercolatorHome.isDebugBuild,
        home: String = NSHomeDirectory()
    ) -> FullDiskAccessProbe {
        let path = probePath(environment: environment, debug: debug, home: home)
        return FullDiskAccessProbe { canOpen(path) }
    }

    /// The path `system` probes (pure, unit-tested).
    static func probePath(environment: [String: String], debug: Bool, home: String) -> String {
        if debug, let override = environment["PERCOLATOR_FULL_DISK_ACCESS_PROBE"], !override.isEmpty { return override }
        return (home as NSString).appendingPathComponent("Library/Application Support/com.apple.TCC/TCC.db")
    }
}
