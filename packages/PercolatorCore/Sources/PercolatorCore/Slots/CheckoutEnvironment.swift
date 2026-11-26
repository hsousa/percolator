import Foundation
import PercolatorProtocol
import Slots

/// The checkout a session's agent and terminal launches belong to (#1016, ADR 0027), as `xcslot` reads it.
enum CheckoutEnvironment {
    /// `base` without an inherited checkout (a daemon started from a session's terminal): what account, probe and namer
    /// launches get.
    static func clearing(_ base: [String: String]) -> [String: String] {
        base.filter { $0.key != SimDestination.checkoutVariable && $0.key != SimDestination.labelVariable }
    }

    /// The session's checkout (canonical root) and label: `<project dir>-<worktree dir>`, a root session `<project dir>`.
    static func checkout(session: Session, project: Project) -> SimulatorOwnership.Checkout {
        var label = URL(fileURLWithPath: project.path).lastPathComponent
        if case let .worktree(path, _, _, _) = session.workspace { label += "-" + URL(fileURLWithPath: path).lastPathComponent }
        return SimulatorOwnership.Checkout(worktree: session.workspace(in: project).canonicalized.path, label: label)
    }

    /// `base` for a launch of `session`: its checkout (canonical) and label, and the opt-out while global
    /// `xcslot.simIsolation` is off.
    static func adding(to base: [String: String], session: Session, project: Project, config: ResolvedConfig) -> [String: String] {
        var environment = base
        let checkout = checkout(session: session, project: project)
        environment[SimDestination.checkoutVariable] = checkout.worktree
        environment[SimDestination.labelVariable] = checkout.label
        // Never set to on: an opt-out inherited or from the person's shell stays.
        if !config.xcslot.simIsolation { environment[SimDestination.isolationVariable] = "0" }
        return environment
    }
}
