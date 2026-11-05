import Foundation
import PercolatorClient
import PercolatorProtocol

/// What a menu bar session row says under its name (#210), pure so the rules are unit-tested.
struct MenuBarRowPresentation: Equatable {
    enum Status: Equatable { case waiting, running }

    let status: Status
    let meta: String

    init(status: Status, pending: PendingRequestSummary?, runningTasks: Int, turnStartedAt: Date?, now: Date) {
        self.status = status
        switch status {
        case .waiting:
            if let pending {
                switch pending.kind {
                case .approval: meta = String(localized: "Approve \(pending.tool)")
                case .question: meta = String(localized: "Question")
                }
            } else {
                meta = String(localized: "Waiting for you")
            }
        case .running:
            var parts: [String] = []
            if let turnStartedAt { parts.append(Self.elapsed(now.timeIntervalSince(turnStartedAt))) }
            if runningTasks == 1 {
                parts.append(String(localized: "1 task"))
            } else if runningTasks > 1 {
                parts.append(String(localized: "\(runningTasks) tasks"))
            }
            meta = parts.isEmpty ? String(localized: "Running") : parts.joined(separator: " · ")
        }
    }

    /// `row.badge` is `.waiting` or `.running` (the menu bar lists only those).
    init(row: SidebarModel.Row, now: Date) {
        self.init(
            status: row.badge == .waiting ? .waiting : .running, pending: row.pending,
            runningTasks: row.runningTasks, turnStartedAt: row.turnStartedAt, now: now)
    }

    /// Spoken label: "<name>, waiting|running, <meta>".
    func accessibilityLabel(name: String) -> String {
        let state = switch status {
        case .waiting: String(localized: "waiting")
        case .running: String(localized: "running")
        }
        return "\(name), \(state), \(meta)"
    }

    /// `0s`…`59s`, `1m`…`59m`, `1h 5m`; never negative.
    static func elapsed(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        if total < 60 { return String(localized: "\(total)s") }
        if total < 3600 { return String(localized: "\(total / 60)m") }
        let minutes = total % 3600 / 60
        return String(localized: "\(total / 3600)h \(minutes)m")
    }
}
