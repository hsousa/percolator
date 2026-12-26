import Foundation
import PercolatorProtocol

/// The words of a landing's steps, builds and times, the same on the transcript's card and in its details (#1607). Pure.
enum LandingWords {
    static func short(_ commit: String) -> String { String(commit.prefix(9)) }

    /// "34 s", "19 min", "1 h 5 min".
    static func duration(_ seconds: Double) -> String {
        // A remote host's number: `Int` traps on one it can't hold.
        guard seconds.isFinite, seconds < 1e9 else { return "" }
        let total = Int(max(0, seconds))
        if total < 60 { return String(localized: "\(total) s", bundle: #bundle) }
        let (hours, minutes) = (total / 3600, total / 60 % 60)
        if hours == 0 { return String(localized: "\(minutes) min", bundle: #bundle) }
        return minutes == 0 ? String(localized: "\(hours) h", bundle: #bundle) : String(localized: "\(hours) h \(minutes) min", bundle: #bundle)
    }

    static func commits(_ count: Int) -> String {
        count == 1 ? String(localized: "1 commit", bundle: #bundle) : String(localized: "\(count) commits", bundle: #bundle)
    }

    static func builds(_ count: Int) -> String {
        count == 1 ? String(localized: "1 build", bundle: #bundle) : String(localized: "\(count) builds", bundle: #bundle)
    }

    /// "2 new commits on main".
    static func newCommits(_ count: Int, branch: String?) -> String {
        switch (count == 1, branch) {
        case (true, let branch?): String(localized: "1 new commit on \(branch)", bundle: #bundle)
        case (true, nil): String(localized: "1 new commit", bundle: #bundle)
        case (false, let branch?): String(localized: "\(count) new commits on \(branch)", bundle: #bundle)
        case (false, nil): String(localized: "\(count) new commits", bundle: #bundle)
        }
    }

    static func step(_ kind: LandingSummary.Step.Kind) -> String {
        switch kind {
        case .rebase: String(localized: "Rebase", bundle: #bundle)
        case .setup: String(localized: "Setup", bundle: #bundle)
        case .checks: String(localized: "Checks", bundle: #bundle)
        case .push: String(localized: "Push", bundle: #bundle)
        case .landed: String(localized: "After landing", bundle: #bundle)
        }
    }

    /// Inside a sentence, on the card.
    static func skipped(_ skip: LandingSummary.Step.Skip?) -> String {
        switch skip {
        case .passedBefore: String(localized: "checks skipped: this work had already passed", bundle: #bundle)
        case .verifiedByAgent: String(localized: "checks skipped: the agent had already run them", bundle: #bundle)
        case .noChecks: String(localized: "this project has no checks", bundle: #bundle)
        case .unknown, nil: String(localized: "checks skipped", bundle: #bundle)
        }
    }

    /// In place of a skipped step's output.
    static func whySkipped(_ step: LandingSummary.Step, now: Date) -> String {
        switch step.skip {
        case .passedBefore:
            step.passedAt.map {
                String(localized: "This work already passed the same checks \(duration(now.timeIntervalSince($0))) ago.", bundle: #bundle)
            } ?? String(localized: "This work already passed the same checks.", bundle: #bundle)
        case .verifiedByAgent: String(localized: "The agent said it had already run the checks on exactly this work.", bundle: #bundle)
        case .noChecks: String(localized: "This project has no checks to run before landing.", bundle: #bundle)
        case .unknown, nil: String(localized: "This step was skipped.", bundle: #bundle)
        }
    }

    /// "and 3 more commits".
    static func more(_ count: Int) -> String {
        count == 1 ? String(localized: "and 1 more commit", bundle: #bundle) : String(localized: "and \(count) more commits", bundle: #bundle)
    }

    static func lastOutput(_ at: Date, now: Date) -> String {
        String(localized: "Last output \(duration(now.timeIntervalSince(at))) ago", bundle: #bundle)
    }

    /// In place of a step's output. `hasLog`: its log is there, but empty.
    static func noOutput(_ step: LandingSummary.Step?, isGone: Bool, hasLog: Bool, now: Date) -> String {
        guard let step else {
            return isGone ? String(localized: "The log is no longer kept.", bundle: #bundle) : String(localized: "No Output", bundle: #bundle)
        }
        switch step.state {
        case .skipped: return whySkipped(step, now: now)
        case .running: return String(localized: "Nothing printed so far.", bundle: #bundle)
        case .passed, .failed, .stopped:
            // Git's own work keeps no log.
            guard isGone || (step.command != nil && !hasLog) else { return String(localized: "This step printed nothing.", bundle: #bundle) }
            return String(localized: "The log is no longer kept.", bundle: #bundle)
        }
    }
}
