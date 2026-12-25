import Foundation
import PercolatorClient
import PercolatorProtocol

/// The merge queue's words, the same in the sidebar, above the composer and on the project page (#1592). Pure; `now` is
/// passed in.
public enum MergeQueueWords {
    /// The row's tooltip and label: the line's words, without Archive When Landed.
    public static func row(_ landing: SessionLanding, now: Date) -> String {
        guard landing.phase == .needsApproval else { return outcome(landing, now: now) }
        if landing.asksMethod { return String(localized: "Asks you how to land", bundle: #bundle) }
        return landing.branch.map { String(localized: "Needs your approval to land on \($0)", bundle: #bundle) }
            ?? String(localized: "Needs your approval to land", bundle: #bundle)
    }

    /// Beside the session's name on the project page: "Checking · 6m", "2nd", "Needs your approval".
    static func entry(_ landing: SessionLanding, now: Date) -> String {
        switch landing.phase {
        case .needsApproval where landing.asksMethod: String(localized: "Asks you how to land", bundle: #bundle)
        case .needsApproval: String(localized: "Needs your approval", bundle: #bundle)
        case .held: String(localized: "Won't land yet", bundle: #bundle)
        case .waiting(let place): ordinal(place)
        case .rebasing, .verifying, .pushing: [step(landing), elapsed(landing, now: now)].compactMap(\.self).joined(separator: " · ")
        }
    }

    /// The line above the composer (#1604): where the work is going first, then where it is: "Landing on main · Checking, 6m",
    /// "Will land on main · 2nd in line", "Won't land yet · Queue paused: main fails its own checks".
    public static func line(_ landing: SessionLanding, now: Date) -> String {
        let archives = landing.archivesSession ? String(localized: "Archives when landed", bundle: #bundle) : nil
        return [ask(landing) ?? outcome(landing, now: now), archives].compactMap(\.self).joined(separator: " · ")
    }

    /// The card is the transcript's last row, above the line.
    private static func ask(_ landing: SessionLanding) -> String? {
        guard landing.phase == .needsApproval else { return nil }
        if landing.asksMethod { return String(localized: "Choose above how this lands", bundle: #bundle) }
        return landing.branch.map { String(localized: "Approve above to land this on \($0)", bundle: #bundle) }
            ?? String(localized: "Approve above to land this", bundle: #bundle)
    }

    private static func outcome(_ landing: SessionLanding, now: Date) -> String {
        if let pause = landing.pause {
            // A push whose answer never came may have landed: only Resume finds out.
            let state = landing.phase == .pushing
                ? String(localized: "Push not confirmed", bundle: #bundle) : String(localized: "Won't land yet", bundle: #bundle)
            return "\(state) · \(paused(pause))"
        }
        if landing.phase == .held { return String(localized: "Won't land yet", bundle: #bundle) }
        if case .waiting(let place) = landing.phase {
            let goal = landing.branch.map { String(localized: "Will land on \($0)", bundle: #bundle) } ?? String(localized: "Will land", bundle: #bundle)
            return "\(goal) · \(String(localized: "\(ordinal(place)) in line", bundle: #bundle))"
        }
        let goal = landing.branch.map { String(localized: "Landing on \($0)", bundle: #bundle) } ?? String(localized: "Landing", bundle: #bundle)
        return [goal, [step(landing), elapsed(landing, now: now)].compactMap(\.self).joined(separator: ", ")].joined(separator: " · ")
    }

    /// "Queue paused: Couldn't read the remote"; the person's own pause needs no reason.
    private static func paused(_ pause: SessionLanding.Pause) -> String {
        pause.message.flatMap { $0.isEmpty ? nil : $0 }.map { String(localized: "Queue paused: \($0)", bundle: #bundle) }
            ?? String(localized: "Queue paused", bundle: #bundle)
    }

    /// The step under way; nil while it waits.
    private static func step(_ landing: SessionLanding) -> String? {
        switch landing.phase {
        case .needsApproval, .held, .waiting: nil
        case .rebasing: String(localized: "Rebasing", bundle: #bundle)
        case .verifying: String(localized: "Checking", bundle: #bundle)
        case .pushing: String(localized: "Pushing", bundle: #bundle)
        }
    }

    /// The line's menu: what the person may do meanwhile.
    static var keepWorking: [String] {
        [
            String(localized: "You can keep working here.", bundle: #bundle),
            String(localized: "New commits aren't included until the agent submits again.", bundle: #bundle),
        ]
    }

    /// "Came back: The checks failed (exit 1)".
    static func returned(_ failure: QueuedLanding.Failure?) -> String {
        failure.flatMap { $0.message.isEmpty ? nil : $0.message }.map { String(localized: "Came back: \($0)", bundle: #bundle) }
            ?? String(localized: "Came back", bundle: #bundle)
    }

    /// The verify command's empty field: what applies without one in the settings, an example before any approval.
    public static func verifyPrompt(_ consent: MergeQueueConsent?) -> String {
        guard let consent else { return "make test" }
        return consent.verify ?? String(localized: "No checks", bundle: #bundle)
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

    /// Under the settings' When row. `settings.suggestsFinished`: the project asks for it, which takes the person's own word.
    public static func moment(_ settings: MergeQueueSettings) -> String {
        if settings.suggestsFinished {
            return String(localized: "The project suggests When It’s Finished. Choose it here to turn it on.", bundle: #bundle)
        }
        return switch settings.moment {
        case .asked: String(localized: "Agents land their work only when you ask.", bundle: #bundle)
        case .finished: String(localized: "Agents land their work once it’s finished and checked, without asking.", bundle: #bundle)
        }
    }

    /// Under the settings' How row.
    public static func method(_ settings: MergeQueueSettings) -> String {
        settings.method.map(MergeQueueConsentModel.detail)
            ?? String(localized: "The first agent that wants to land its work asks you.", bundle: #bundle)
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
