import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// Turns the workspace's intents into daemon calls (#435): every tab change goes out as `layout.apply` (terminals via
/// `terminal.open`/`terminal.close`) and the view redraws from the next `session.upserted`; nothing is applied locally.
/// Selection, focus and the split (#1263) are this device's (`ClientSceneState`): showing a tab or changing the split never
/// writes the daemon layout, so the Mac's stays as it was. A refusal shows in the workspace's alert.
@MainActor
struct WorkspaceActions {
    let store: DaemonStore
    let session: Session
    let width: WorkspaceWidth
    @Binding var scene: ClientSceneState
    @Binding var lastSecondary: LayoutRegion?
    @Binding var errorMessage: String?
    @Binding var confirmingClose: TabCloseConfirmation?

    /// The store's current copy: another client may have changed the layout since the view's.
    private var layout: SessionLayout { (store.session(session.id) ?? session).effectiveLayout }

    /// Shows an open tab, in `pane` while a split shows (its title menu's row; the other half's tab swaps over), else in
    /// the split's right half when it isn't on screen (a link, a jump), else as the one pane's: selected and focused.
    func show(_ surface: Surface, in pane: SplitSide? = nil) {
        let target = store.session(session.id) ?? session
        let presentation = presentation(of: target)
        if let pane, let next = presentation.splitShowing(surface, in: pane) {
            scene.setSplit(next, for: session.id)
        } else if pane == nil, let next = presentation.splitPlacing(surface) {
            scene.setSplit(next, for: session.id)
        }
        select(surface, in: target)
    }

    /// This session as the workspace presents it now: what the split rules read.
    func presentation(of target: Session? = nil) -> WorkspacePresentation {
        let target = target ?? store.session(session.id) ?? session
        return WorkspacePresentation(
            session: target, selection: scene.selections[target.id.description] ?? SurfaceSelection(),
            focus: scene.focus(in: target), lastSecondary: lastSecondary, unseen: [], split: scene.split(for: target.id),
            width: width, providers: store.providers)
    }

    /// Stores a split change (nil = none), focusing `focus` (the tab kept alone when the split closes).
    func setSplit(_ split: SessionSplit?, focus: Surface? = nil) {
        guard let split else { return }
        scene.setSplit(split, for: session.id)
        let target = store.session(session.id) ?? session
        if let focus { scene.setFocus(focus, in: target) }
    }

    /// Shows and focuses `agent`'s tab for a transcript jump (#1085, `WorkspacePresentation.agentJumpOps`): a closed
    /// agent comes back first (`agent.reopen`, ADR 0056: iOS has no Reopen Closed Tab), a missing tab opens, a collapsed region shows. An archived session's layout can't change: only a tab that shows is selected,
    /// else the workspace says why. False: the tab couldn't be shown.
    @discardableResult
    func openAgentTab(_ agent: AgentID) async -> Bool {
        var target = store.session(session.id) ?? session
        if target.status != .archived, target.closedAgents?.contains(where: { $0.id == agent }) == true {
            do { target = try await store.reopenAgent(agent) } catch {
                errorMessage = ErrorMessage.text(for: error)
                return false
            }
        }
        guard let ops = WorkspacePresentation.agentJumpOps(
            agent, in: target.effectiveLayout, isArchived: target.status == .archived) else {
            errorMessage = String(localized: "Restore \(target.name) to open that agent's tab.")
            return false
        }
        if !ops.isEmpty {
            guard let updated = await apply(ops) else { return false }
            target = updated
        }
        place(.agent(agent), in: target)
        return true
    }

    /// Shows the setup chat of this project's workspace (#1383), started when none is open.
    func setUpProject() async {
        do { await openAgentTab(try await store.setUpProject(session.projectID).agent) } catch { errorMessage = ErrorMessage.text(for: error) }
    }

    /// Hides the Overview's out-of-date card for that change, on every device (#1731).
    func dismissSetupChange(_ change: String) async {
        do { try await store.dismissSetupChange(session.projectID, change: change) } catch { errorMessage = ErrorMessage.text(for: error) }
    }

    /// Hides the Overview's setup card on every device.
    func dismissProjectSetup() async {
        do { try await store.dismissProjectSetup(session.projectID) } catch { errorMessage = ErrorMessage.text(for: error) }
    }

    /// Opens `agent`'s Tasks tab (#926: the composer's chip, a task link, Show Tasks), or shows it when open, optionally
    /// with one task selected; nothing for a provider without background tasks.
    func openTasks(agent: AgentID, selecting key: String? = nil, model: TasksModel) async {
        guard store.offersTasks(for: agent) else { return }
        let surface = Surface.tasks(agent)
        var target = store.session(session.id) ?? session
        // An archived session's layout can't change: only a Tasks tab that shows is selected, else the workspace says why.
        guard let ops = WorkspacePresentation.openOps(
            surface, in: target.effectiveLayout, isArchived: target.status == .archived) else {
            errorMessage = String(localized: "Restore \(target.name) to open its tasks.")
            return
        }
        if !ops.isEmpty {
            // Refused: nothing opened, so nothing selected either.
            guard let updated = await apply(ops) else { return }
            target = updated
        }
        if let key { model.select(key) }
        place(surface, in: target)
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

    /// Shows `agent`'s open tab (a tapped notification, an agent just added); a closed agent has none: nothing changes.
    func showAgent(_ agent: AgentID) {
        guard layout.region(of: .agent(agent)) != nil else { return }
        show(.agent(agent))
    }

    /// An agent New Agent just added to `added`, its tab last in main: shown, in `region` when Open… named another.
    func showAdded(_ agent: AgentID, in added: Session, region: LayoutRegion?) async {
        let surface = Surface.agent(agent)
        place(surface, in: added)
        guard let region, region != .main,
              let moved = await apply(TabMove.ops(moving: surface, to: region, before: nil, in: added.effectiveLayout)) else { return }
        select(surface, in: moved)
    }

    /// Closes a tab: a terminal through `terminal.close`, an agent with its tabs through `agent.close` (ADR 0056; one the
    /// daemon says works asks, `stoppingWork` is that answer), their emptied regions collapsing after.
    func close(_ surface: Surface, stoppingWork: Bool = false) async {
        let layout = layout
        do {
            if case .agent(let id) = surface {
                let emptying = TabClose.emptying(removing: [surface, .tasks(id)], from: layout)
                try await store.closeAgent(id, force: stoppingWork)
                if !emptying.isEmpty { _ = try await store.applyLayout(emptying, to: session.id) }
            } else if case .terminal(let id) = surface {
                let emptied = TabClose.emptiedRegion(removing: surface, from: layout)
                try await store.closeTerminal(id)
                if let emptied { _ = try await store.applyLayout(TabClose.emptying(emptied), to: session.id) }
            } else {
                let ops = TabClose.ops(closing: surface, in: layout)
                guard !ops.isEmpty else { return }
                _ = try await store.applyLayout(ops, to: session.id)
            }
        } catch {
            if case .agent(let id) = surface, (error as? ProtocolError)?.code == .workRunning {
                confirmingClose = TabCloseConfirmation(stopping: id, in: store.session(session.id) ?? session)
            } else {
                errorMessage = ErrorMessage.text(for: error)
            }
        }
    }

    /// Restarts an exited terminal's shell (#443); true when the daemon did, else the workspace's alert says why.
    @discardableResult
    func restart(_ terminal: TerminalID) async -> Bool {
        do {
            _ = try await store.restartTerminal(terminal)
            return true
        } catch {
            errorMessage = ErrorMessage.text(for: error)
            return false
        }
    }

    /// Opens a new tab of `kind` where `SessionLayout.openingRegion` puts it (#1284: iOS never picks an area) and shows it.
    func open(_ kind: NewTabKind) async {
        await open(kind, in: kind.openingRegion(in: layout))
    }

    /// Open… (#1428): a new tab of `kind` in `region` (nil: `SessionLayout.openingRegion`'s choice); an open Diff or Files
    /// tab shows where it is.
    func open(_ kind: NewTabKind, region: LayoutRegion?) async {
        if let surface = kind.surface, layout.region(of: surface) != nil { return show(surface) }
        await open(kind, in: region ?? kind.openingRegion(in: layout))
    }

    /// Open… (#1428): `panel.open` in `region` (nil: the daemon's choice), the tab remembered where it lands; the
    /// refusal's text, or nil. Never the workspace's alert: the palette shows it.
    func openPanel(_ panel: String, props: [String: JSONValue]?, region: LayoutRegion?) async -> String? {
        do {
            let surface = Surface.panel(try await store.openPanel(session: session.id, panel: panel, props: props, region: region).id)
            remember(surface, in: layout.region(of: surface) ?? layout.openingRegion(for: surface, named: region))
            return nil
        } catch {
            return ErrorMessage.text(for: error)
        }
    }

    /// Opens a new tab of `kind` in `region` and shows it.
    private func open(_ kind: NewTabKind, in region: LayoutRegion) async {
        let before = layout
        if let surface = kind.surface {
            guard let updated = await apply(kind.openOps(in: region, layout: before)) else { return }
            place(surface, in: updated)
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
            remember(surface, in: region)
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

    /// Opens the simulator tab on `udid`, or shows the session's tab already on it (the build queue's Show in Session),
    /// where the daemon puts it; selected and focused.
    func openSimulator(udid: String) async {
        let before = layout
        do {
            let surface = Surface.simulator(try await store.openSimulatorTab(session: session.id, udid: udid, region: nil))
            remember(surface, in: before.region(of: surface) ?? before.openingRegion(for: surface))
        } catch {
            errorMessage = ErrorMessage.text(for: error)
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
            remember(surface, in: region)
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
            let wasOpen = before.region(of: surface) != nil
            let region = before.region(of: surface) ?? before.openingRegion(for: surface)
            remember(surface, in: region)
            // A new tab shows its region as one opened on the Mac would; showing an open one changes nothing there.
            if !wasOpen, region != .main, layout.isCollapsed(region) {
                _ = try await store.applyLayout(.setCollapsed(region, false), to: session.id)
            }
        } catch {
            errorMessage = ErrorMessage.text(for: error)
        }
    }

    /// The tab a panel's click opened (#1695): the pane goes to it, unlike after a `layout.revealed` alone, which any agent can
    /// cause. One already closed again (a terminal whose command is over) leaves the pane as it is.
    func showOpened(_ surface: Surface) async {
        guard await store.tabArrives(surface, in: session.id) else { return }
        show(surface)
    }

    /// A tab opened here: shown where `show` puts it (a split's right half, else the one pane).
    private func place(_ surface: Surface, in target: Session) {
        if let next = presentation(of: target).splitPlacing(surface) { scene.setSplit(next, for: session.id) }
        select(surface, in: target)
    }

    /// A tab the daemon is about to add (the mirror may not have it yet): selected, focused and, while a split shows,
    /// stored as its right half; all resolved on read.
    private func remember(_ surface: Surface, in region: LayoutRegion) {
        if let next = presentation().splitPlacing(surface) { scene.setSplit(next, for: session.id) }
        scene.rememberSelection(surface, in: region, session: session.id)
        scene.rememberFocus(surface, in: session.id)
        if region != .main { lastSecondary = region }
    }

    private func select(_ surface: Surface, in session: Session) {
        scene.select(surface, in: session)
        scene.setFocus(surface, in: session)
        if let region = session.effectiveLayout.region(of: surface), region != .main { lastSecondary = region }
    }
}
