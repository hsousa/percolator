import Foundation
import PercolatorProtocol

/// The words a running tool's row shows for what the agent reported about it (#586): a permission check wins over the
/// elapsed time; nil when there is nothing to say.
enum ToolActivityText {
    static func label(_ activity: ToolActivity?) -> String? {
        guard let activity else { return nil }
        if activity.checkingPermission == true { return String(localized: "Checking permission…", bundle: #bundle) }
        guard let seconds = activity.elapsedSeconds else { return nil }
        return String(localized: "Running… \(duration(seconds))", bundle: #bundle)
    }

    /// "45s", "3m", "1h", "1h 5m": heartbeats come every 30 s, so minutes are as fine as it gets past the first one.
    static func duration(_ seconds: Int) -> String {
        if seconds < 60 { return "\(seconds)s" }
        let minutes = seconds / 60
        if minutes < 60 { return "\(minutes)m" }
        let hours = minutes / 60, rest = minutes % 60
        return rest == 0 ? "\(hours)h" : "\(hours)h \(rest)m"
    }
}
