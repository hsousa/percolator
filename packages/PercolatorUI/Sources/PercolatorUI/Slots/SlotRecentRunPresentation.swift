import Foundation
import PercolatorClient
import PercolatorProtocol

/// One row of Settings > Build queue > Recent runs (`slots.timelines`, #707). Pure.
public struct SlotRecentRunPresentation: Equatable, Sendable, Identifiable {
    public let id: String
    /// The label, else the command, else the job id.
    public let title: String
    /// `project · worktree folder · pool` (`SlotJobPresentation.place`).
    public let detail: String
    /// Succeeded, Failed · exit N (· running again, · passed on second run: #1615), Ended · no exit recorded, Running, Waiting.
    public let state: String
    /// `5m ago` from the end (else start, else enqueue); nil without a date.
    public let when: String?
    public let isFailure: Bool
    public let symbol: String

    /// `build-queue-run-<jobID>`.
    public var accessibilityID: String { "build-queue-run-\(id)" }
    public var accessibilityLabel: String { [title, detail, state, when].compactMap(\.self).joined(separator: ", ") }

    /// `sessionName`: the name of the session a merge queue's run was landing, nil when there is none or it is unknown.
    public init(run: SlotTimelineSummary, sessionName: (SessionID) -> String?, now: Date) {
        id = run.jobID
        title = [run.label, run.command].first { !$0.isEmpty } ?? run.jobID
        let place = SlotJobPresentation.place(
            project: run.project, worktree: run.worktree, mergeQueue: run.mergeQueue,
            sessionName: run.mergeQueue?.sessionID.flatMap(sessionName))
        detail = (place + [SlotPoolPresentation.displayName(forPool: run.pool)]).filter { !$0.isEmpty }.joined(separator: " · ")
        switch (run.ended, run.exit) {
        case (true, 0?):
            state = String(localized: "Succeeded", bundle: #bundle)
            isFailure = false
            symbol = "checkmark.circle"
        case (true, let code?):
            state = switch run.rerun {
            case nil: String(localized: "Failed · exit \(code)", bundle: #bundle)
            case .running: String(localized: "Failed · exit \(code) · running again", bundle: #bundle)
            case .passed: String(localized: "Failed · exit \(code) · passed on second run", bundle: #bundle)
            }
            isFailure = run.rerun == nil
            symbol = run.rerun?.symbol ?? "xmark.circle"
        case (true, nil):
            state = String(localized: "Ended · no exit recorded", bundle: #bundle)
            isFailure = true
            symbol = "questionmark.circle"
        case (false, _):
            isFailure = false
            if run.startedAt == nil {
                state = String(localized: "Waiting", bundle: #bundle)
                symbol = "hourglass"
            } else {
                state = String(localized: "Running", bundle: #bundle)
                symbol = "hammer"
            }
        }
        let stamp = run.ended ? (run.endedAt ?? run.startedAt ?? run.enqueuedAt) : (run.startedAt ?? run.enqueuedAt)
        when = stamp.map { String(localized: "\(SlotStatus.age(now.timeIntervalSince($0))) ago", bundle: #bundle) }
    }
}

/// Whether the output tail is scrolled to its end (it then follows new lines; scrolled up it stays put). Pure.
public enum SlotOutputFollow {
    /// Points from the end still counted as the end.
    public static let tolerance: CGFloat = 16

    public static func isAtBottom(offsetY: CGFloat, visibleHeight: CGFloat, contentHeight: CGFloat) -> Bool {
        offsetY + visibleHeight >= contentHeight - tolerance
    }
}
