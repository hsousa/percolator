import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// The palette's New Session page (#866), and New Agent's (#1454, no header): a header line (project ▾ · workspace ▾, each a list step), the real composer
/// (↵ creates, ⌘↵ without opening it; its settings chip holds provider + account, model, effort, mode, where each comes from on hover) and the
/// last refusal. Draws `NewSessionDraft` only.
public struct NewSessionView: View {
    let model: PaletteModel
    let draft: NewSessionDraft
    @State private var focused = false
    @Environment(\.paletteGeometry) private var geometry
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(model: PaletteModel, draft: NewSessionDraft) {
        self.model = model
        self.draft = draft
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if draft.sessionID == nil {
                header
                    .padding(.horizontal, Spacing.xl)
                    .padding(.top, Spacing.l)
            }
            if let item = draft.workItem {
                WorkItemLine(item: item, title: draft.workItemTitle)
                    .padding(.horizontal, Spacing.xl)
                    .padding(.top, Spacing.m)
            }
            Spacer(minLength: Spacing.m)
            if let error = draft.error {
                Text(error)
                    .font(.callout)
                    .foregroundStyle(.statusError)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, Spacing.xl)
                    .transition(.opacity)
                    .accessibilityIdentifier("palette-new-session-error")
            }
            Composer(
                session: draft.composerAgent, isTurnActive: false, focus: $focused, disabled: nil,
                // The draft's text target, one writer (`NewSessionDraft.composerTarget`).
                initialText: draft.composerTarget.initialText, onDraftChange: draft.composerTarget.write,
                toolbar: toolbar,
                model: draft.composer, projectCommands: draft.projectCommands, hostCommands: draft.hostCommands,
                providerID: draft.target.provider.rawValue, providerSlashCommands: draft.providerInfo.slashCommands, attachments: draft.attachmentsInput,
                commandDetails: draft.commandDetails, commandUsage: draft.commandUsage,
                onSlashCommandUsed: { [draft] in draft.slashCommandUsed($0) },
                startsInBackground: draft.sessionID == nil)
        }
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: draft.error)
        .overlayPreferenceValue(SlashPopoverRequestKey.self) { request in
            SlashPopoverLayer(request: request)
                .animation(Motion.toggle(reduceMotion: reduceMotion), value: request?.isDrawn == true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(draft.sessionID == nil ? "palette-new-session" : "palette-new-agent")
        .task {
            // One turn later: set while the page is being attached, the field isn't in the panel yet.
            try? await Task.sleep(for: .milliseconds(100))
            guard !Task.isCancelled else { return }
            focused = true
        }
        // The ⌘K options list took the keyboard (its own field); closing it without a step hands it back to the composer.
        // Off then on: the binding may still read true while the field lost first responder.
        .onChange(of: model.actionList == nil) { _, closed in
            guard closed else { return }
            focused = false
            Task { @MainActor in focused = true }
        }
        // Once per project (a project switch starts its own load; this joins it).
        .task { await draft.ensureBranches() }
    }

    private var header: some View {
        HStack(spacing: Spacing.s) {
            step(
                draft.project?.name ?? String(localized: "Project", bundle: #bundle), symbol: "folder",
                mark: draft.project.map { PaletteProjectMark($0, host: draft.host) }, id: "palette-new-session-project"
            ) {
                model.pushPage(draft.projectPage)
            }
            Text(verbatim: "·").foregroundStyle(.secondary)
            step(draft.workspaceTitle, symbol: "arrow.triangle.branch", mark: nil, id: "palette-new-session-workspace") {
                // Its list is the branches as they are now: wait for a load still running.
                Task { [model, draft] in
                    await draft.ensureBranches()
                    model.pushPage(draft.workspacePage)
                }
            }
            Spacer()
        }
    }

    private func step(_ title: String, symbol: String, mark: PaletteProjectMark?, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: Spacing.xs) {
                if let mark { PaletteProjectMarkView(mark: mark, size: geometry.symbolWidth - 2) } else { Image(systemName: symbol) }
                Text(verbatim: title).lineLimit(1)
                Image(systemName: "chevron.down").font(.caption2)
            }
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(Text(verbatim: title))
        .accessibilityIdentifier(id)
    }

    private var toolbar: ComposerToolbar {
        ComposerToolbar(
            input: draft.statusBarInput, onPick: { [draft] in draft.pick($0) }, state: draft.statusBarState,
            source: { [draft] field in draft.sourceText(field.defaultsField) }, account: accountRow)
    }

    private var accountRow: ComposerAccountRow {
        ComposerAccountRow(
            id: "palette-new-session-account", groups: draft.accountGroups, selection: draft.target,
            onSelect: { [draft] in draft.setTarget($0) }, onSetUp: draft.onSetUp)
    }
}

/// The issue a new session is started on, above its message.
private struct WorkItemLine: View {
    let item: WorkItem
    let title: String?

    var body: some View {
        HStack(spacing: Spacing.xs) {
            Image(systemName: "smallcircle.filled.circle").accessibilityHidden(true)
            Text(verbatim: "\(item.repository ?? "")\(item.reference)").foregroundStyle(.secondary)
            if let title { Text(verbatim: title).lineLimit(1).truncationMode(.tail) }
        }
        .font(.callout)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("palette-new-session-item")
    }
}

extension ComposerToolbar.Field {
    /// The host-setting field it shows.
    var defaultsField: AgentDefaultsPresentation.Field {
        switch self {
        case .model: .model
        case .effort: .effort
        case .mode: .permissionMode
        }
    }
}
