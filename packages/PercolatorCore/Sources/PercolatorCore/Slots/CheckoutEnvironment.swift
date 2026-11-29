import Foundation
import PercolatorProtocol
import SlotsClient

/// The checkout a session's agent and terminal launches belong to (#1016, ADR 0027), as `xcslot` reads it.
enum CheckoutEnvironment {
    /// `base` without an inherited checkout (a daemon started from a session's terminal): what account, probe and namer
    /// launches get.
    static func clearing(_ base: [String: String]) -> [String: String] {
        base.filter { $0.key != SlotsEnvironment.checkout && $0.key != SlotsEnvironment.checkoutLabel && $0.key != uiScreen }
    }

    /// Whether a Mac UI test without a VM may take this screen (`xcslot`'s shim: `0` refuses, `1` allows, unset = the
    /// checkout's `.percolator.json`). `Slots` can't be imported here.
    static let uiScreen = "XCSLOT_UI_SCREEN"

    enum Launch {
        case agent, terminal
    }

    /// `base` for a launch with the project's screen choice (#1011): `1`/`0` when set. Unset: an agent gets `0` (agents never
    /// take the screen unless the project says so), a terminal nothing (the person's own terminals may).
    static func addingUIScreen(to base: [String: String], project: Project, launch: Launch) -> [String: String] {
        var environment = base
        switch (project.uiTestsScreen, launch) {
        case (true?, _): environment[uiScreen] = "1"
        case (false?, _), (nil, .agent): environment[uiScreen] = "0"
        case (nil, .terminal): environment[uiScreen] = nil
        }
        return environment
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
        environment[SlotsEnvironment.checkout] = checkout.worktree
        environment[SlotsEnvironment.checkoutLabel] = checkout.label
        // Never set to on: an opt-out inherited or from the person's shell stays.
        if !config.xcslot.simIsolation { environment[SlotsEnvironment.simIsolation] = "0" }
        return environment
    }
}
