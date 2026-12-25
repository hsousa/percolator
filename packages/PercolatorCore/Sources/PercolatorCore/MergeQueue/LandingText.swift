import Foundation
import PercolatorProtocol

/// What agents are told about how a project's work lands (ADR 0065): at launch, when the queue refuses, and when it gives work
/// back. THE home of these words, so all three say the same.
enum LandingText {
    static let precedence = """
        This goes before what the project's own instructions say about landing; what the person asks you directly goes before both.
        """

    /// The launch hint's paragraph. `settings` nil: not known, as if nobody said.
    static func launch(_ settings: LandingSettings?) -> String {
        let finished = settings?.landsWhenFinished == true
        let once = finished
            ? "Once the work you were given is finished and checked, land it without being asked" : "When you are asked to land your work"
        switch settings?.method {
        case nil:
            return """
                Landing: \(once), in whatever way (a push to the remote's default branch, a merge or a pull request): commit it and call \
                `merge_queue_submit` first. This project hasn't said how its work lands, so Percolator asks the person and you get \
                their answer. \(precedence) \(mechanics)\(finished ? "" : " Submit only work you were asked to land.")
                """
        case .queue:
            return """
                Landing: work in this project lands through Percolator's merge queue. \(once): commit it and call `merge_queue_submit` \
                instead of rebasing and pushing yourself. \(precedence) \(mechanics)\(finished ? "" : " Submit only work you were asked to land.")
                """
        case .pullRequest:
            return "Landing: work in this project lands through pull requests. \(once): \(pullRequest) \(precedence)"
        case .leave:
            return "Landing: the person lands the work in this project. \(leave) \(precedence)"
        }
    }

    private static let mechanics = """
        Percolator rebases, checks and pushes it while you are done; it sets the session's outcome when it lands, so submitting \
        needs no `session_report`, and starts a turn here when it can't land. `merge_queue_status` shows where it is and \
        `merge_queue_remove` takes it out.
        """

    private static let pullRequest = """
        commit it, push your branch to the remote (never its default branch), open a pull request with the tools you have (such as \
        `gh`), then call `session_report` with `handoff` and the pull request's link. Percolator doesn't follow or merge it.
        """

    private static let leave = """
        When the work is finished, leave it committed on its branch, don't push or merge it, and call `session_report` with \
        `handoff`, naming the branch.
        """

    /// Why `merge_queue_submit` takes nothing here, and what to do.
    static func refusal(_ method: LandingMethod) -> String {
        switch method {
        case .queue: "Work in this project lands through the merge queue."
        case .pullRequest: "Work in this project lands through pull requests, not the merge queue. To land it: \(pullRequest)"
        case .leave: "The person lands the work in this project, not the merge queue. \(leave)"
        }
    }

    /// The advice in a returned entry's turn. `shares`: the choice is for everyone.
    static func returned(_ method: LandingMethod, shares: Bool) -> String {
        let commit = """
            The person chose this for everyone who works on the project: in this checkout, set `landing.method` to \
            "\(method.rawValue)" in `.percolator.json` at the repository's root (create the file if there is none, keep everything else \
            in it), and commit that with your work.
            """
        return switch method {
        case .queue: "\(commit) Then submit it again with `merge_queue_submit`."
        case .pullRequest: "\(shares ? commit + " " : "")The person wants it to land through a pull request: \(pullRequest)"
        case .leave: "\(shares ? commit + " " : "")The person lands it. \(leave)"
        }
    }
}
