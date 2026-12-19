import Foundation

/// Whether the daemon executable moves known conversations out of the person's real homes at startup (ADR 0054). Only a
/// daemon on its default home: one with `PERCOLATOR_HOME` set (fixture, UI-test and demo daemons) knows no conversation
/// of the person's, and its fixture ids must never take a real rollout or transcript away.
public enum ConversationMoveSwitch {
    /// The person's own home when the move runs, else nil.
    public static func userHome(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL? {
        guard (environment["PERCOLATOR_HOME"] ?? "").isEmpty else { return nil }
        return URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
    }
}
