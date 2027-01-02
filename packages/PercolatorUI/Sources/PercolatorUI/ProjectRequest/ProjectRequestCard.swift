import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// The project an agent asks for (#1732) as a request card: what it is, the name, space and location the person may change,
/// and the reason as the agent's words, then Deny | Allow. Once allowed, how far it is. Text never truncates or scrolls inside
/// the card. Ids: `project-request`, `project-request-question|reason|folder|repository|name|git|problem|progress`,
/// `project-request-allow|deny|cancel`, and `PlacementRows`' with the prefix `project-request`.
struct ProjectRequestCard: View {
    @Bindable var model: ProjectRequestModel
    /// ⌘↩ / ⌘⌫ answer (the card is the surface's current request).
    var bindsShortcuts: Bool
    let chooseLocation: @MainActor (LocationPickerModel) -> Void
    /// ⌘⌫ deletes to the line's start while the name is typed.
    @FocusState private var editing: Bool
    @Environment(\.transcriptStyle) private var style
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var padding: CGFloat { style.requestCard.card.padding }

    var body: some View {
        PendingCard {
            PendingCardHeader(eyebrow: model.eyebrow, text: model.title, textID: "project-request-question", needsYou: !model.isAdding)
            PendingCardHairline()
            details.padding(padding).frame(maxWidth: .infinity, alignment: .leading)
            if model.isAdding { adding } else { footer }
        }
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: model.isAdding)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: model.problem)
        .task { await model.start() }
        .task(id: model.armKey) {
            do { try await Task.sleep(for: ProjectRequestModel.armDelay) } catch { return }
            model.arm()
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("project-request")
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: Spacing.l) {
            Text(verbatim: model.reason).textSelection(.enabled).accessibilityIdentifier("project-request-reason")
            if let folder = model.folder {
                fact(Text("Folder", bundle: .module)) {
                    Text(verbatim: folder).font(.callout.monospaced()).textSelection(.enabled)
                        .accessibilityIdentifier("project-request-folder")
                }
                FolderRiskNote(risk: model.pending.request.risk, accessibilityID: "project-request-risk")
            }
            if let repository = model.repository {
                fact(Text("Repository", bundle: .module)) {
                    Text(verbatim: repository.title).textSelection(.enabled).accessibilityIdentifier("project-request-repository")
                    if let url = repository.url {
                        Text(verbatim: url).font(.callout.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                }
            }
            choices.disabled(model.isAdding)
            if let problem = model.problem { self.problem(problem).transition(.opacity) }
            Text(verbatim: model.footnote).font(.callout).foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var choices: some View {
        if model.showsName {
            fact(Text("Name", bundle: .module)) {
                TextField(text: $model.name, prompt: model.isNew ? nil : Text("Found in its files", bundle: .module)) {
                    Text("Name", bundle: .module)
                }
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .submitLabel(.done)
                #endif
                .focused($editing)
                .accessibilityIdentifier("project-request-name")
            }
        }
        if model.makesFolder {
            PlacementRows(
                placement: model.placement, check: model.destination, hostName: model.hostName, idPrefix: "project-request",
                truncates: false, chooseSpace: choose) {
                    editing = false
                    chooseLocation(model.makePicker())
                }
        } else if !model.placement.choices.isEmpty {
            HStack(spacing: Spacing.m) {
                Text("Space", bundle: .module).font(.callout).foregroundStyle(.secondary)
                Spacer()
                SpaceMenu(spaces: model.placement.choices, selection: model.placement.space, accessibilityID: "project-request-space", choose: choose)
            }
        }
        if model.isNew {
            VStack(alignment: .leading, spacing: Spacing.xs) {
                Toggle(isOn: $model.usesGit) { Text("Git repository", bundle: .module) }
                    .accessibilityIdentifier("project-request-git")
                Text(verbatim: NewProjectText.gitNote(model.usesGit)).font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private func choose(_ space: SpaceID) { Task { await model.placement.choose(space: space) } }

    /// A label over its value: paths and addresses take the card's width.
    private func fact(_ label: Text, @ViewBuilder _ value: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            label.font(.callout).foregroundStyle(.secondary)
            value()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func problem(_ problem: ProjectRequestModel.Problem) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            if let title = problem.title { Text(verbatim: title).foregroundStyle(.statusError) }
            Text(verbatim: problem.explanation)
                .foregroundStyle(problem.title == nil ? AnyShapeStyle(.statusError) : AnyShapeStyle(.secondary))
                .accessibilityIdentifier("project-request-problem")
            if !problem.commands.isEmpty {
                Text(verbatim: problem.commands.joined(separator: "\n")).font(.callout.monospaced())
            }
            if let detail = problem.detail { Text(verbatim: detail).font(.callout.monospaced()).foregroundStyle(.secondary) }
        }
        .textSelection(.enabled)
    }

    private var adding: some View {
        PendingCardFooter {
            HStack(spacing: Spacing.m) {
                if let fraction = model.clone.flatMap(CloneText.fraction) {
                    ProgressView(value: fraction).progressViewStyle(.circular).controlSize(.small)
                } else {
                    ProgressView().controlSize(.small)
                }
                Text(verbatim: model.progress).monospacedDigit().foregroundStyle(.secondary)
                    .accessibilityIdentifier("project-request-progress")
            }
        } trailing: {
            if model.canCancel {
                Button { Task { await model.cancelClone() } } label: { PendingCardButtonLabel(title: Text("Cancel", bundle: .module)) }
                    .buttonStyle(PendingCardButtonStyle())
                    .accessibilityIdentifier("project-request-cancel")
            }
        }
    }

    private var keys: Bool { bindsShortcuts && !editing }

    private var footer: some View {
        PendingCardFooter {
            Button { Task { await model.answer(.deny) } } label: {
                PendingCardButtonLabel(title: Text("Deny", bundle: .module), keys: keys ? ["⌘", "⌫"] : [])
            }
            .buttonStyle(PendingCardButtonStyle(destructive: true))
            .keyboardShortcut(keys ? KeyboardShortcut(.delete, modifiers: .command) : nil)
            .accessibilityIdentifier("project-request-deny")
            .disabled(!model.canDeny)
        } trailing: {
            Button { Task { await model.answer(.allow) } } label: {
                PendingCardButtonLabel(title: Text("Allow", bundle: .module), keys: keys ? ["⌘", "↩"] : [], onAccent: true)
            }
            .buttonStyle(PendingCardButtonStyle(prominent: true))
            .keyboardShortcut(keys ? KeyboardShortcut(.return, modifiers: .command) : nil)
            .accessibilityIdentifier("project-request-allow")
            .disabled(!model.canAllow)
        }
    }
}

/// The card as a transcript row (`PendingQuestion.Payload.project`), on the surface's model for the request.
struct PendingProjectRequestRow: View {
    let pending: PendingProjectRequest
    let host: PendingQuestionHost

    var body: some View {
        if let model = host.projectModel?(pending) {
            ProjectRequestCard(
                model: model,
                bindsShortcuts: host.shortcutOwner == PendingQuestion(project: pending).id && host.surfaceHasFocus && !host.composerFocused,
                chooseLocation: { host.chooseLocation?($0) })
                // Also as it appears: the request may have changed while another chat was shown.
                .onChange(of: pending, initial: true) { model.update(pending) }
                .simultaneousGesture(TapGesture().onEnded { host.onFocusGained?() })
        }
    }
}
