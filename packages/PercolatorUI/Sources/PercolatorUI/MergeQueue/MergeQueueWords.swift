import Foundation
import PercolatorClient
import PercolatorProtocol

/// The merge queue's words, the same in the sidebar, above the composer and on the project page (#1592). Pure; `now` is
/// passed in.
public enum MergeQueueWords {
    /// "In the merge queue: 2nd" / "Verifying for main, 6m": the row's tooltip and label.
    public static func row(_ landing: SessionLanding, now: Date) -> String {
        let state = state(landing)
        switch landing.phase {
        case .needsApproval: return state
        case .waiting(let place): return paused(String(localized: "\(state): \(ordinal(place))", bundle: #bundle), landing)
        case .rebasing, .verifying, .pushing:
            guard let elapsed = elapsed(landing, now: now) else { return paused(state, landing) }
            return String(localized: "\(state), \(elapsed)", bundle: #bundle)
        }
    }

    private static func paused(_ text: String, _ landing: SessionLanding) -> String {
        landing.isPaused ? String(localized: "\(text), queue paused", bundle: #bundle) : text
    }

    /// Beside the session's name on the project page: "Verifying · 6m", "2nd", "Needs your approval".
    static func entry(_ landing: SessionLanding, now: Date) -> String {
        let state: String
        switch landing.phase {
        case .needsApproval: return String(localized: "Needs your approval", bundle: #bundle)
        case .waiting(let place): return ordinal(place)
        case .rebasing: state = String(localized: "Rebasing", bundle: #bundle)
        case .verifying: state = String(localized: "Verifying", bundle: #bundle)
        case .pushing: state = String(localized: "Pushing", bundle: #bundle)
        }
        return [state, elapsed(landing, now: now)].compactMap(\.self).joined(separator: " · ")
    }

    /// The line above the composer: "Verifying for main · 6m", "In the merge queue for main · 2nd · Paused".
    public static func line(_ landing: SessionLanding, now: Date) -> String {
        var parts: [String]
        switch landing.phase {
        case .needsApproval: parts = [state(landing)]
        case .waiting(let place):
            let target = landing.branch.map { String(localized: "In the merge queue for \($0)", bundle: #bundle) } ?? state(landing)
            parts = [target, ordinal(place)]
        case .rebasing, .verifying, .pushing: parts = [state(landing), elapsed(landing, now: now)].compactMap(\.self)
        }
        if landing.isPaused, landing.phase != .needsApproval { parts.append(String(localized: "Paused", bundle: #bundle)) }
        if landing.archivesSession { parts.append(String(localized: "Archives when landed", bundle: #bundle)) }
        return parts.joined(separator: " · ")
    }

    /// What it is doing, without place or time.
    static func state(_ landing: SessionLanding) -> String {
        switch (landing.phase, landing.branch) {
        case (.waiting, _): String(localized: "In the merge queue", bundle: #bundle)
        case (.needsApproval, let branch?): String(localized: "Needs your approval to land on \(branch)", bundle: #bundle)
        case (.needsApproval, nil): String(localized: "Needs your approval to land", bundle: #bundle)
        case (.rebasing, let branch?): String(localized: "Rebasing onto \(branch)", bundle: #bundle)
        case (.rebasing, nil): String(localized: "Rebasing", bundle: #bundle)
        case (.verifying, let branch?): String(localized: "Verifying for \(branch)", bundle: #bundle)
        case (.verifying, nil): String(localized: "Verifying", bundle: #bundle)
        case (.pushing, let branch?): String(localized: "Pushing to \(branch)", bundle: #bundle)
        case (.pushing, nil): String(localized: "Pushing", bundle: #bundle)
        }
    }

    /// The run's time in minutes, nil in its first one: it is re-read every 30 s only.
    static func elapsed(_ landing: SessionLanding, now: Date) -> String? {
        guard landing.isRunning, let start = landing.startedAt else { return nil }
        let seconds = now.timeIntervalSince(start)
        return seconds < 60 ? nil : SidebarRowText.elapsed(seconds)
    }

    /// "2nd".
    static func ordinal(_ place: Int) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .ordinal
        return formatter.string(from: place as NSNumber) ?? "\(place)"
    }

    /// Why the queue stands still, on its banner. The daemon words the reason.
    static func pauseTitle(_ pause: MergeQueuePauseInfo) -> String {
        pause.reason == .person || pause.message.isEmpty
            ? String(localized: "Paused", bundle: #bundle) : String(localized: "Paused: \(pause.message)", bundle: #bundle)
    }

    /// "2 sessions are waiting."; nil for none.
    static func waiting(_ count: Int) -> String? {
        switch count {
        case 0: nil
        case 1: String(localized: "1 session is waiting.", bundle: #bundle)
        default: String(localized: "\(count) sessions are waiting.", bundle: #bundle)
        }
    }

    /// "main on origin".
    public static func target(_ destination: MergeQueueDestination) -> String {
        String(localized: "\(destination.branch) on \(destination.remote)", bundle: #bundle)
    }

    /// The approved commands, under the target: "Checked with make. After landing: deploy".
    public static func commands(_ consent: MergeQueueConsent) -> String {
        let checks = consent.verify.map { String(localized: "Checked with \($0)", bundle: #bundle) } ?? String(localized: "Lands without checks", bundle: #bundle)
        return consent.landed.map { String(localized: "\(checks). After landing: \($0)", bundle: #bundle) } ?? checks
    }

    /// "The project folder is 3 commits behind main."
    static func folder(behind: Int, branch: String) -> String {
        switch behind {
        case 0: String(localized: "The project folder is up to date.", bundle: #bundle)
        case 1: String(localized: "The project folder is 1 commit behind \(branch).", bundle: #bundle)
        default: String(localized: "The project folder is \(behind) commits behind \(branch).", bundle: #bundle)
        }
    }

    /// Why it stays where it is; nil when the daemon gives no reason this app knows.
    static func folderReason(_ status: ProjectFolderStatus, branch: String) -> String? {
        let detail = status.detail.flatMap { $0.isEmpty ? nil : $0 }
        return switch (status.reason, detail) {
        case (.off, _): String(localized: "Updating it after a landing is turned off.", bundle: #bundle)
        case (.inUse, let work?): String(localized: "\(work) is still running. The folder updates after that.", bundle: #bundle)
        case (.inUse, nil): String(localized: "Something is still running there. The folder updates after that.", bundle: #bundle)
        case (.otherBranch, let other?): String(localized: "It’s on \(other).", bundle: #bundle)
        case (.otherBranch, nil): String(localized: "It isn’t on a branch.", bundle: #bundle)
        case (.ownCommits, _): String(localized: "It has commits that aren’t on \(branch).", bundle: #bundle)
        case (.uncommitted, _): String(localized: "It has uncommitted changes.", bundle: #bundle)
        case (.operation, let operation?): String(localized: "A \(operation) is under way there.", bundle: #bundle)
        case (.operation, nil): String(localized: "Another git command is running there.", bundle: #bundle)
        case (.fileInTheWay, let path?): String(localized: "\(path) isn’t tracked, and \(branch) has a file there.", bundle: #bundle)
        case (.fileInTheWay, nil): String(localized: "A file there isn’t tracked, and \(branch) has one of its own.", bundle: #bundle)
        case (.failed, let message): message ?? String(localized: "The update failed.", bundle: #bundle)
        case (.unknown, _), (nil, _): nil
        }
    }

    /// Why a settings row's Shared value isn't the one used.
    public static func difference(_ difference: MergeQueueSettings.BranchDifference) -> String {
        let branch = difference.branch
        return switch (difference.isPending, difference.value) {
        case (true, let value?): String(localized: "The shared value applies once it’s on \(branch), which now has: \(value)", bundle: #bundle)
        case (true, nil): String(localized: "The shared value applies once it’s on \(branch).", bundle: #bundle)
        case (false, let value): String(localized: "\(branch) still shares: \(value ?? "")", bundle: #bundle)
        }
    }

    /// A log's part as its heading.
    static func logPart(_ name: String) -> String {
        switch name {
        case "setup": String(localized: "Setup", bundle: #bundle)
        case "verify": String(localized: "Checks", bundle: #bundle)
        case "push": String(localized: "Push", bundle: #bundle)
        case "landed": String(localized: "After landing", bundle: #bundle)
        default: name
        }
    }
}
