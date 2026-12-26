import Foundation
import PercolatorProtocol

/// A landing's steps and builds as its details list them (#1607). Pure; `now` is passed in.
struct LandingSteps: Equatable {
    enum State: Equatable {
        case running, passed, failed, skipped, stopped
        /// Still to come.
        case pending
        /// Only its output is known: an older daemon.
        case unknown

        init(_ state: LandingSummary.Step.State) {
            self = switch state {
            case .running: .running
            case .passed: .passed
            case .failed: .failed
            case .skipped: .skipped
            case .stopped: .stopped
            }
        }
    }

    struct Row: Equatable, Identifiable {
        let kind: LandingSummary.Step.Kind
        let state: State
        let title: String
        /// "11 min", "Skipped".
        let time: String?
        var id: LandingSummary.Step.Kind { kind }
        var accessibilityLabel: String { [title, state.words, time].compactMap(\.self).joined(separator: ", ") }
    }

    struct Build: Equatable, Identifiable {
        let id: String
        let title: String
        let state: LandingSummary.Build.State
        /// What the second run of its failed tests does or did (#1615).
        let rerun: SlotRerun?
        /// It is such a second run.
        let isRerun: Bool
        /// "7 min", "2nd in line".
        let time: String?
        var isFailure: Bool { state == .failed && rerun == nil }
        var symbol: String? { rerun.map(\.symbol) ?? state.symbol }
        /// Under the title, so that the symbol and its color never say it alone.
        var note: String? { rerun.map(\.words) ?? (isRerun ? String(localized: "Second run", bundle: #bundle) : nil) }
        var accessibilityLabel: String { [title, note, rerun == nil ? state.words : nil, time].compactMap(\.self).joined(separator: ", ") }
    }

    /// The log of each step's command, as `MergeQueueLog.Part.name`.
    static func part(_ kind: LandingSummary.Step.Kind) -> String? {
        switch kind {
        case .rebase: nil
        case .setup: "setup"
        case .checks: "verify"
        case .push: "push"
        case .landed: "landed"
        }
    }

    let rows: [Row]

    /// `parts`: the logs that exist; steps the summary lacks follow from them. `runsLanded`: a command follows the landing.
    init(_ summary: LandingSummary?, parts: Set<String>, runsLanded: Bool, now: Date) {
        let isLive = switch summary?.state {
        case .rebasing, .verifying, .pushing: true
        case .waiting, .landed, .returned, .removed, nil: false
        }
        rows = LandingSummary.Step.Kind.allCases.compactMap { kind in
            if let step = summary?.step(kind) {
                return Row(kind: kind, state: State(step.state), title: LandingWords.step(kind), time: Self.time(step, now: now))
            }
            if summary?.steps.isEmpty != false, let part = Self.part(kind), parts.contains(part) {
                return Row(kind: kind, state: .unknown, title: LandingWords.step(kind), time: nil)
            }
            guard isLive, kind == .checks || kind == .push || (kind == .landed && runsLanded) else { return nil }
            return Row(kind: kind, state: .pending, title: LandingWords.step(kind), time: nil)
        }
    }

    /// What needs a look first: the step that runs, else the one that failed, else the checks.
    var first: LandingSummary.Step.Kind? {
        (rows.first { $0.state == .running } ?? rows.first { $0.state == .failed } ?? rows.first { $0.kind == .checks && $0.state != .pending }
            ?? rows.last { $0.state != .pending } ?? rows.first)?.kind
    }

    static func builds(of kind: LandingSummary.Step.Kind, in summary: LandingSummary?, now: Date) -> [Build] {
        (summary?.builds ?? []).filter { $0.step == kind }.map { build in
            let time: String? = switch build.state {
            case .waiting: build.position.map { String(localized: "\(MergeQueueWords.ordinal($0)) in line", bundle: #bundle) } ?? String(localized: "Waiting", bundle: #bundle)
            case .running: build.startedAt.map { LandingWords.duration(now.timeIntervalSince($0)) }
            case .passed, .failed, .ended: build.seconds.map(LandingWords.duration)
            }
            return Build(
                id: build.id, title: build.label, state: build.state, rerun: build.state == .failed ? build.rerun : nil,
                isRerun: build.rerunOf != nil, time: time)
        }
    }

    private static func time(_ step: LandingSummary.Step, now: Date) -> String? {
        switch step.state {
        case .skipped: String(localized: "Skipped", bundle: #bundle)
        case .running: LandingWords.duration(now.timeIntervalSince(step.startedAt))
        case .passed, .failed, .stopped: step.seconds.map(LandingWords.duration)
        }
    }

    /// Under the title: "Landing on main · 11 min", "Landed on main", "Came back from the merge queue".
    static func headline(_ summary: LandingSummary, now: Date) -> String? {
        let branch = summary.branch
        switch summary.state {
        case .waiting:
            return branch.map { String(localized: "Will land on \($0)", bundle: #bundle) } ?? String(localized: "Will land", bundle: #bundle)
        case .rebasing, .verifying, .pushing:
            let goal = branch.map { String(localized: "Landing on \($0)", bundle: #bundle) } ?? String(localized: "Landing", bundle: #bundle)
            guard ticks(summary), let start = summary.steps.first?.startedAt else { return goal }
            return "\(goal) · \(LandingWords.duration(now.timeIntervalSince(start)))"
        case .landed:
            return branch.map { String(localized: "Landed on \($0)", bundle: #bundle) } ?? String(localized: "Landed", bundle: #bundle)
        case .returned: return String(localized: "Came back from the merge queue", bundle: #bundle)
        case .removed: return String(localized: "Removed from the merge queue", bundle: #bundle)
        case nil:
            guard summary.entryID == nil else { return nil }
            return String(localized: "The checks on their own, without new work", bundle: #bundle)
        }
    }

    /// Something still changes with the clock.
    static func ticks(_ summary: LandingSummary?) -> Bool { summary?.steps.contains { $0.state == .running } == true }
}

extension LandingSteps.State {
    var symbol: String? {
        switch self {
        case .running: nil
        case .passed: "checkmark.circle.fill"
        case .failed: "xmark.circle.fill"
        case .skipped: "arrow.uturn.right.circle"
        case .stopped: "stop.circle"
        case .pending: "circle.dashed"
        case .unknown: "circle.fill"
        }
    }

    var words: String? {
        switch self {
        case .running: String(localized: "Running", bundle: #bundle)
        case .passed: String(localized: "Passed", bundle: #bundle)
        case .failed: String(localized: "Failed", bundle: #bundle)
        case .stopped: String(localized: "Stopped", bundle: #bundle)
        case .pending: String(localized: "Not started", bundle: #bundle)
        // Its time column says it.
        case .skipped, .unknown: nil
        }
    }
}

extension SlotRerun {
    var symbol: String {
        switch self {
        case .running: "arrow.clockwise.circle"
        case .passed: "checkmark.arrow.trianglehead.counterclockwise"
        }
    }

    var words: String {
        switch self {
        case .running: String(localized: "Failed, running again", bundle: #bundle)
        case .passed: String(localized: "Passed on second run", bundle: #bundle)
        }
    }
}

extension LandingSummary.Build.State {
    var symbol: String? {
        switch self {
        case .running: nil
        case .waiting: "hourglass"
        case .passed: "checkmark.circle"
        case .failed: "xmark.circle"
        case .ended: "questionmark.circle"
        }
    }

    var words: String? {
        switch self {
        case .waiting: nil
        case .running: String(localized: "Running", bundle: #bundle)
        case .passed: String(localized: "Passed", bundle: #bundle)
        case .failed: String(localized: "Failed", bundle: #bundle)
        case .ended: String(localized: "Ended", bundle: #bundle)
        }
    }
}
