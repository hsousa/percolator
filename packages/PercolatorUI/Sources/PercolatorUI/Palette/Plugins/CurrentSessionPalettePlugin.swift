import Foundation
import PercolatorClient
import PercolatorProtocol

/// The palette's "This Session" section: the window's own session's actions as first-class rows (what a Sessions row
/// offers in its ⌘K list, minus Open), so ⌘K inside a session finds Archive, New Terminal and the rest by typing. Shown
/// in the empty state too; never a Recent pick (the actions don't change with use). Nothing without a live window session.
@MainActor public final class CurrentSessionPalettePlugin: PalettePlugin {
    public static let section = PaletteSection(id: "this-session", title: paletteText("This Session"), order: 5)

    public let id = "this-session"
    public let sections = [CurrentSessionPalettePlugin.section]
    public let scopes = [PaletteScope(id: "this-session", title: paletteText("This Session"), sections: ["this-session"])]
    private let source: any PaletteSource
    private let actions: any PaletteActions

    public init(source: any PaletteSource, actions: any PaletteActions) {
        self.source = source
        self.actions = actions
    }

    public func items(in context: PaletteContext) -> [PaletteItem] {
        guard let id = context.session, let session = source.sessions(on: context.windowHost).first(where: { $0.id == id }),
              session.status != .archived
        else { return [] }
        let host = context.windowHost
        let project = source.projects(on: host).first { $0.id == session.projectID }
        var rows = SessionsPalettePlugin.sessionActions(for: session, project: project, host: host, actions: actions).map { action in
            PaletteItem(
                id: "this-session:\(action.id)", title: action.title, symbol: action.symbol, section: Self.section.id,
                // Stopping the session is interrupting its agent: found by either word.
                keywords: ["session", session.name] + (action.id == "stop" ? ["interrupt"] : []), host: host, actions: [action])
        }
        // The agent's rows go before the ones that end things (the section's first row stays the default pick).
        let ending: Set<String> = ["this-session:revoke-spawn-plan", "this-session:stop", "this-session:archive"]
        let index = rows.firstIndex { ending.contains($0.id) } ?? rows.endIndex
        rows.insert(contentsOf: agentRows(of: session, in: context), at: index)
        return rows
    }

    public func emptyStateItems(in context: PaletteContext) -> [PaletteItem] { items(in: context) }
    public func recentItems(in context: PaletteContext) -> [PaletteItem] { [] }
}

// MARK: The agent's rows (#1318)

extension CurrentSessionPalettePlugin {
    /// The focused agent tab's, else the session's only agent; with several and none focused, none (never guessed).
    private func agentID(of session: Session, focused: AgentID?) -> AgentID? {
        if let focused, session.agents.contains(where: { $0.id == focused }) { return focused }
        return session.soleAgent?.id
    }

    private func agentRows(of session: Session, in context: PaletteContext) -> [PaletteItem] {
        let host = context.windowHost
        guard let id = agentID(of: session, focused: context.agent),
              let agent = source.agent(id, in: session, on: host) else { return [] }
        let status = StatusBarModel(agent.status, now: .now)
        var rows: [PaletteItem] = []
        if status.showsModels {
            rows.append(pickRow(
                .model, title: paletteText("Change Model…"), symbol: "cpu", current: status.modelLabel,
                options: status.models.map { ($0.value, $0.displayName) }, checked: status.checkedModel,
                agent: id, host: host))
        }
        if status.showsEffort {
            rows.append(pickRow(
                .effort, title: paletteText("Change Effort…"), symbol: "gauge.with.dots.needle.50percent", current: status.effortLabel,
                options: status.effortLevels.map { ($0, StatusBarModel.effortLabel($0)) },
                checked: status.checkedEffort, agent: id, host: host))
        }
        if status.showsModes {
            rows.append(pickRow(
                .permissionMode, title: paletteText("Change Permission Mode…"), symbol: "hand.raised", current: status.modeLabel,
                options: status.modes.map { ($0, status.label(forMode: $0)) }, checked: status.checkedMode,
                agent: id, host: host))
        }
        if actions.capabilities.contains(.agents) {
            let actions = actions, sessionID = session.id
            rows.append(PaletteItem(
                id: "this-session:agent-rename", title: paletteText("Rename Agent…"), symbol: "pencil", section: Self.section.id,
                keywords: ["name", "tab"], host: host,
                actions: [PaletteAction(id: "rename", title: paletteText("Rename…"), effect: .pushPage {
                    actions.renameAgent(id, in: sessionID, on: host)
                })]))
        }
        if agent.context.compact?.enabled == true {
            rows.append(commandRow(
                .compact, id: "compact", title: paletteText("Compact Conversation"), symbol: "arrow.down.right.and.arrow.up.left",
                keywords: ["context", "summarize"], agent: id, host: host))
        }
        if agent.context.clear?.enabled == true {
            // A provider without slash commands starts a new chat instead (`ContextMenuModel`).
            let title = agent.listsCommands ? paletteText("Clear Conversation") : paletteText("New Chat")
            rows.append(commandRow(
                .clear, id: "clear", title: title, symbol: "eraser", keywords: ["context", "clear", "reset"], agent: id, host: host))
        }
        return rows
    }

    private func commandRow(
        _ command: PaletteAgentCommand, id: String, title: String, symbol: String, keywords: [String], agent: AgentID, host: HostRef
    ) -> PaletteItem {
        let actions = actions
        return PaletteItem(
            id: "this-session:agent-\(id)", title: title, symbol: symbol, section: Self.section.id, keywords: keywords, host: host,
            actions: [PaletteAction(id: "run", title: paletteText("Run")) { actions.run(command, agent: agent, on: host) }])
    }

    /// A row opening a step of `options`, the current one checked; its keywords are the options, so typing a model's or
    /// mode's name finds it.
    private func pickRow(
        _ field: HostSettingKey.AgentDefaultField, title: String, symbol: String, current: String,
        options: [(value: String, label: String)], checked: String?, agent: AgentID, host: HostRef
    ) -> PaletteItem {
        let actions = actions
        let id = field == .permissionMode ? "mode" : field.rawValue
        let pageID = "this-session:agent-\(id)"
        let values = options.map { option in
            PaletteItem(
                id: "\(pageID):\(option.value)", title: option.label, section: pageID, keywords: [option.value],
                actions: [PaletteAction(id: "set", title: paletteText("Set")) {
                    actions.run(.pick(field, option.value), agent: agent, on: host)
                }], recordsUse: false, isChecked: option.value == checked)
        }
        let page = PalettePage(id: pageID, title: title, content: .list(values))
        return PaletteItem(
            id: pageID, title: title, subtitle: current, symbol: symbol, section: Self.section.id,
            keywords: [id] + options.flatMap { [$0.label, $0.value] }, host: host,
            actions: [PaletteAction(id: "choose", title: paletteText("Choose…"), effect: .push(page))])
    }
}
