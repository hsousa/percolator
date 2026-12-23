import Foundation
import PercolatorProtocol

/// What the sidebar says when a host's stored projects aren't shown (#1515): never the plain "No Projects". Pure.
public struct DatabaseProblemPresentation: Equatable, Sendable {
    public let title: String
    public let message: String
    /// The daemon runs without its database: also said above a list with projects added meanwhile, which won't last.
    public let savesNothing: Bool

    public enum Placement: Equatable, Sendable {
        /// `DatabaseProblemEmptyState`, over the empty list.
        case emptyState
        /// `notice(host:)`, in the place for notices, while the list has rows.
        case notice
    }

    /// Where the sidebar says it: always somewhere while the host shows no projects; with projects only while they
    /// won't be saved (nil: nowhere).
    public func placement(hasProjects: Bool, hasGroups: Bool) -> Placement? {
        if hasProjects { return savesNothing ? .notice : nil }
        return hasGroups ? .notice : .emptyState
    }

    /// `hostName`: the host as this client names it.
    public init(_ problem: DatabaseProblem, hostName: String) {
        savesNothing = problem.reason == .openFailed || problem.reason == .newerSchema
        switch problem.reason {
        case .openFailed:
            title = String(localized: "Couldn't Load Projects", bundle: #bundle)
            let reason = problem.detail.map { " (\($0))" } ?? ""
            message = String(
                localized: "Percolator's database on \(hostName) couldn't be opened\(reason). Nothing was deleted, but nothing is saved until the daemon restarts.",
                bundle: #bundle
            )
        case .newerSchema:
            title = String(localized: "Update Percolator to See Projects", bundle: #bundle)
            message = String(
                localized: "A newer version of Percolator saved the projects on \(hostName). Nothing was deleted, but nothing is saved until Percolator is updated there.",
                bundle: #bundle
            )
        case .startedEmpty:
            title = String(localized: "Projects Were Lost", bundle: #bundle)
            let kept = problem.detail.map { " " + String(localized: "The damaged file is kept at \($0).", bundle: #bundle) } ?? ""
            message = String(
                localized: "Percolator's database on \(hostName) was damaged and had no usable backup, so it started empty.", bundle: #bundle
            ) + kept
        case .unreadable:
            title = String(localized: "Couldn't Read Projects", bundle: #bundle)
            message = String(
                localized: "Projects are saved on \(hostName), but this version of Percolator can't read them. Nothing was deleted.", bundle: #bundle
            )
        }
    }
}
