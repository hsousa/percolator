import PercolatorProtocol
import SwiftUI

/// The agent a kept agent surface shows now (ADR 0016, #794), for work that finishes after the surface may have been
/// shown another agent (a queued message's Edit, an attach): that work focuses the composer only while its agent is
/// still the one shown. A plain class in `@State`, set from the body: it never invalidates a view.
@MainActor
final class AgentSurfaceShown {
    private(set) var agent: AgentID?

    /// The agent of the last focus restore.
    private var restored: AgentID?

    func show(_ agent: AgentID) { self.agent = agent }

    /// A focus restore for `agent` starts: true when it is a kept surface's switch to another agent (its field is in
    /// the window: restore at once); false for the first one or the same agent again (the view appeared: wait for the
    /// field to be attached).
    func restoring(_ agent: AgentID) -> Bool {
        defer { restored = agent }
        return restored.map { $0 != agent } ?? false
    }

    /// `base` for work done for `agent`: reads pass; taking focus lands only while `agent` is shown (or nothing is yet),
    /// a loss always does (the field reports its own resign through the binding it holds, maybe a pass old).
    func focus(_ base: Binding<Bool>, for agent: AgentID) -> Binding<Bool> {
        Binding(get: { base.wrappedValue }, set: { [weak self] value in
            guard !value || (self?.agent.map { $0 == agent } ?? true) else { return }
            base.wrappedValue = value
        })
    }
}
