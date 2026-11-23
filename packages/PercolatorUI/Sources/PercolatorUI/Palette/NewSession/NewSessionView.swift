import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// The palette's New Session page (#866): a header line (project ▾ · workspace ▾, each a list step), the real composer
/// (↵ creates), the last refusal, and the session's own status bar (provider + account, model, effort, mode; where each
/// comes from on hover). Draws `NewSessionDraft` only.
public struct NewSessionView: View {
    let model: PaletteModel
    let draft: NewSessionDraft
    @State private var focused = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(model: PaletteModel, draft: NewSessionDraft) {
        self.model = model
        self.draft = draft
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, Spacing.xl)
                .padding(.top, Spacing.l)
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
                statusBar: draft.statusBarInput, onPick: { [draft] in draft.pick($0) },
                model: draft.composer, projectCommands: draft.projectCommands, hostCommands: draft.hostCommands,
                providerID: draft.target.provider.rawValue, providerSlashCommands: draft.providerInfo.slashCommands, attachments: draft.attachmentsInput,
                commandDetails: draft.commandDetails, commandUsage: draft.commandUsage,
                onSlashCommandUsed: { [draft] in draft.slashCommandUsed($0) })
            statusBar
        }
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: draft.error)
        .overlayPreferenceValue(SlashPopoverRequestKey.self) { request in
            SlashPopoverLayer(request: request)
                .animation(Motion.toggle(reduceMotion: reduceMotion), value: request?.isDrawn == true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("palette-new-session")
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
            step(draft.project?.name ?? String(localized: "Project", bundle: #bundle), symbol: "folder", id: "palette-new-session-project") {
                model.pushPage(draft.projectPage)
            }
            Text(verbatim: "·").foregroundStyle(.secondary)
            step(draft.workspaceTitle, symbol: "arrow.triangle.branch", id: "palette-new-session-workspace") {
                // Its list is the branches as they are now: wait for a load still running.
                Task { [model, draft] in
                    await draft.ensureBranches()
                    model.pushPage(draft.workspacePage)
                }
            }
            Spacer()
        }
    }

    private func step(_ title: String, symbol: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: Spacing.xs) {
                Image(systemName: symbol)
                Text(verbatim: title).lineLimit(1)
                Image(systemName: "chevron.down").font(.caption2)
            }
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(Text(verbatim: title))
        .accessibilityIdentifier(id)
    }

    private var statusBar: some View {
        HStack(spacing: StatusBar.itemSpacing) {
            if draft.offersAccountMenu {
                ProviderAccountPicker(
                    title: "", id: "palette-new-session-account", groups: draft.accountGroups,
                    selection: Binding(get: { draft.target }, set: { draft.setTarget($0) }), onSetUp: draft.onSetUp)
                    .labelsHidden()
                    .font(.caption)
                    .padding(.leading, Spacing.xl)
                    .padding(.bottom, Spacing.s)
            }
            StatusBar(
                input: draft.statusBarInput, onPick: { [draft] in draft.pick($0) }, state: draft.statusBarState,
                source: { [draft] field in draft.sourceText(field.defaultsField) })
        }
    }
}

extension StatusBar.Field {
    /// The host-setting field it shows.
    var defaultsField: AgentDefaultsPresentation.Field {
        switch self {
        case .model: .model
        case .effort: .effort
        case .mode: .permissionMode
        }
    }
}
