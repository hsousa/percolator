import PercolatorClient
import PercolatorProtocol

/// Turns a view's intent into daemon calls, selecting what it opened and reporting errors in the window's alert.
/// Nothing is applied locally: the layout only ever changes through the daemon's `session.upserted`.
@MainActor
struct WorkspaceActions {
    let store: DaemonStore
    let scene: SceneModel

    func openTerminal(in session: Session) async {
        do {
            _ = try await store.openTerminal(session: session.id)
            // The daemon adds the terminal's tab to the bottom region but does not un-collapse it: reveal the panel.
            let updated = try await store.applyLayout(.setCollapsed(.bottom, false), to: session.id)
            if let terminal = updated.terminals.last { scene.state.select(.terminal(terminal.id), in: updated) }
        } catch {
            scene.errorMessage = UserMessage.text(for: error)
        }
    }

    func openDiff(in session: Session) async {
        await apply(.openTab(.diff, in: .main, at: nil), to: session, selecting: .diff)
    }

    func setCollapsed(_ region: LayoutRegion, _ collapsed: Bool, in session: Session) async {
        await apply(.setCollapsed(region, collapsed), to: session, selecting: nil)
    }

    func setFraction(_ region: LayoutRegion, _ fraction: Double, in session: Session) async {
        await apply(.setFraction(region, fraction), to: session, selecting: nil)
    }

    func close(_ surface: Surface, in session: Session) async {
        do {
            if case .terminal(let id) = surface {
                try await store.closeTerminal(id)
            } else {
                _ = try await store.applyLayout(.closeTab(surface), to: session.id)
            }
        } catch {
            scene.errorMessage = UserMessage.text(for: error)
        }
    }

    func reorder(_ ops: [LayoutOp], in session: Session) async {
        do {
            for operation in ops { _ = try await store.applyLayout(operation, to: session.id) }
        } catch {
            scene.errorMessage = UserMessage.text(for: error)
        }
    }

    func restart(_ terminal: TerminalID) async {
        do { _ = try await store.restartTerminal(terminal) } catch { scene.errorMessage = UserMessage.text(for: error) }
    }

    private func apply(_ operation: LayoutOp, to session: Session, selecting surface: Surface?) async {
        do {
            let updated = try await store.applyLayout(operation, to: session.id)
            if let surface { scene.state.select(surface, in: updated) }
        } catch {
            scene.errorMessage = UserMessage.text(for: error)
        }
    }
}
