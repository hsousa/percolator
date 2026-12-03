import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// Turns the workspace's intents into daemon calls (#435): every tab change goes out as `layout.apply` (terminals via
/// `terminal.open`/`terminal.close`) and the view redraws from the next `session.upserted`; nothing is applied locally.
/// Selection and focus are this device's (`ClientSceneState`). A refusal shows in the workspace's alert.
@MainActor
struct WorkspaceActions {
    let store: DaemonStore
    let session: Session
    let isCompact: Bool
    @Binding var scene: ClientSceneState
    @Binding var lastSecondary: LayoutRegion?
    @Binding var errorMessage: String?

    /// The store's current copy: another client may have changed the layout since the view's.
    private var layout: SessionLayout { (store.session(session.id) ?? session).effectiveLayout }

    /// Shows an open tab: reveals its collapsed region first at regular width, then selects and focuses it.
    func show(_ surface: Surface) async {
        var target = store.session(session.id) ?? session
        let ops = WorkspacePresentation.showOps(surface, in: target.effectiveLayout, isCompact: isCompact)
        if !ops.isEmpty {
            guard let updated = await apply(ops) else { return }
            target = updated
        }
        select(surface, in: target)
    }

    /// Shows and focuses `agent`'s tab for a transcript jump (#1085, `WorkspacePresentation.agentJumpOps`): a closed one
    /// opens, a collapsed region shows. An archived session's layout can't change: only a tab that shows is selected,
    /// else the workspace says why. False: the tab couldn't be shown.
    @discardableResult
    func openAgentTab(_ agent: AgentID) async -> Bool {
        var target = store.session(session.id) ?? session
        guard let ops = WorkspacePresentation.agentJumpOps(
            agent, in: target.effectiveLayout, isCompact: isCompact, isArchived: target.status == .archived) else {
            errorMessage = String(localized: "Restore \(target.name) to open that agent's tab.")
            return false
        }
        if !ops.isEmpty {
            guard let updated = await apply(ops) else { return false }
            target = updated
        }
        select(.agent(agent), in: target)
        return true
    }

    /// Opens `agent`'s Tasks tab (#926: the composer's chip, a task link, Show Tasks), or shows it when open, optionally
    /// with one task selected; nothing for a provider without background tasks.
    func openTasks(agent: AgentID, selecting key: String? = nil, model: TasksModel) async {
        guard store.offersTasks(for: agent) else { return }
        let surface = Surface.tasks(agent)
        var target = store.session(session.id) ?? session
        // An archived session's layout can't change: only a Tasks tab that shows is selected, else the workspace says why.
        guard let ops = WorkspacePresentation.openOps(
            surface, in: target.effectiveLayout, isCompact: isCompact, isArchived: target.status == .archived) else {
            errorMessage = String(localized: "Restore \(target.name) to open its tasks.")
            return
        }
        if !ops.isEmpty {
            // Refused: nothing opened, so nothing selected either.
            guard let updated = await apply(ops) else { return }
            target = updated
        }
        if let key { model.select(key) }
        select(surface, in: target)
    }

    func apply(_ ops: [LayoutOp]) async -> Session? {
        guard !ops.isEmpty else { return nil }
        do {
            return try await store.applyLayout(ops, to: session.id)
        } catch {
            errorMessage = ErrorMessage.text(for: error)
            return nil
        }
    }

    /// Closes a tab the session lets close; a terminal through `terminal.close`, its emptied region collapsing after.
    func close(_ surface: Surface) async {
        let layout = layout
        do {
            if case .terminal(let id) = surface {
                let emptied = TabClose.emptiedRegion(removing: surface, from: layout)
                try await store.closeTerminal(id)
                if let emptied { _ = try await store.applyLayout(TabClose.emptying(emptied), to: session.id) }
            } else {
                let ops = TabClose.ops(closing: surface, in: layout)
                guard !ops.isEmpty else { return }
                _ = try await store.applyLayout(ops, to: session.id)
            }
        } catch {
            errorMessage = ErrorMessage.text(for: error)
        }
    }

    /// Opens a new tab of `kind` in `region` and shows it.
    func open(_ kind: NewTabKind, in region: LayoutRegion) async {
        let before = layout
        if let surface = kind.surface {
            guard let updated = await apply(kind.openOps(in: region, layout: before)) else { return }
            select(surface, in: updated)
            return
        }
        if kind == .simulator {
            await openSimulator(in: region)
            return
        }
        if kind == .browser {
            await openBrowser(in: region)
            return
        }
        do {
            let info = try await store.openTerminal(session: session.id)
            let surface = Surface.terminal(info.id)
            // The tab may not be in the mirror yet: remembered, resolved on read.
            scene.rememberSelection(surface, in: region, session: session.id)
            scene.rememberFocus(surface, in: session.id)
            if region != .main { lastSecondary = region }
            let ops = NewTabKind.placeTerminalOps(surface, in: region, layout: before)
            if !ops.isEmpty { _ = try await store.applyLayout(ops, to: session.id) }
        } catch {
            errorMessage = ErrorMessage.text(for: error)
        }
    }

    /// A simulator tab with no device chosen yet (#294, `simulator.openTab` in `region`); its picker chooses the device.
    private func openSimulator(in region: LayoutRegion) async {
        await openNewTab(in: region) {
            .simulator(try await store.openSimulatorTab(session: session.id, udid: nil, region: region))
        }
    }

    /// A new blank browser tab (#444, `browser.open` with no URL, in `region`); its address field takes the focus.
    private func openBrowser(in region: LayoutRegion) async {
        await openNewTab(in: region) {
            .browser(try await store.openBrowser(session: session.id, url: "", region: region))
        }
    }

    /// A tab the daemon opens in `region` (`open` returns its surface): selected and focused, its region revealed when
    /// collapsed. The tab may not be in the mirror yet: remembered, resolved on read.
    private func openNewTab(in region: LayoutRegion, _ open: () async throws -> Surface) async {
        do {
            let surface = try await open()
            scene.rememberSelection(surface, in: region, session: session.id)
            scene.rememberFocus(surface, in: session.id)
            if region != .main { lastSecondary = region }
            if region != .main, layout.isCollapsed(region) {
                _ = try await store.applyLayout(.setCollapsed(region, false), to: session.id)
            }
        } catch {
            errorMessage = ErrorMessage.text(for: error)
        }
    }

    /// Opens `path`'s preview tab (`preview.open`, #1173), or shows the session's tab already on it, where the daemon puts
    /// it (`SessionLayout.openingRegion`); selected and focused.
    func openPreview(path: String) async {
        let before = layout
        do {
            let tab = try await store.openPreviewTab(session: session.id, path: path, region: nil)
            let surface = Surface.preview(tab.id)
            let region = before.region(of: surface) ?? before.openingRegion(for: surface)
            scene.rememberSelection(surface, in: region, session: session.id)
            scene.rememberFocus(surface, in: session.id)
            if region != .main { lastSecondary = region }
            if region != .main, layout.isCollapsed(region) {
                _ = try await store.applyLayout(.setCollapsed(region, false), to: session.id)
            }
        } catch {
            errorMessage = ErrorMessage.text(for: error)
        }
    }

    func toggleSecondary(show: Bool) async {
        _ = await apply(WorkspacePresentation.secondaryToggleOps(show: show, in: layout))
    }

    private func select(_ surface: Surface, in session: Session) {
        scene.select(surface, in: session)
        scene.setFocus(surface, in: session)
        if let region = session.effectiveLayout.region(of: surface), region != .main { lastSecondary = region }
    }
}
