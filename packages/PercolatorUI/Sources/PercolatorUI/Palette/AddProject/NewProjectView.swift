import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// Add Project's New tab (#368). Draws `NewProjectDraft`; ↵ is the palette's (`PaletteModel.handle`).
struct NewProjectView: View {
    @Bindable var draft: NewProjectDraft
    /// Another space was picked (`AddProjectDraft.choose(space:)`).
    let chooseSpace: @MainActor (SpaceID) -> Void
    /// Opens the location picker over the form.
    let chooseLocation: @MainActor (LocationPickerModel) -> Void
    @FocusState private var nameFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.paletteGeometry) private var geometry

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: Spacing.l) {
                    VStack(alignment: .leading, spacing: Spacing.xs) {
                        Text(paletteText("Name")).font(.callout).foregroundStyle(.secondary)
                        TextField(paletteText("Name"), text: $draft.name, prompt: Text(verbatim: "moon-garden"))
                            .textFieldStyle(.roundedBorder)
                            .autocorrectionDisabled()
                            #if os(iOS)
                            .textInputAutocapitalization(.never)
                            .submitLabel(.go)
                            .onSubmit { Task { await draft.commit() } }
                            #endif
                            .focused($nameFocused)
                            .accessibilityIdentifier("palette-new-name")
                    }
                    PlacementRows(
                        placement: draft.placement, check: draft.destination, hostName: draft.hostName, idPrefix: "palette-new",
                        chooseSpace: chooseSpace, chooseLocation: openPicker)
                    VStack(alignment: .leading, spacing: Spacing.xs) {
                        Toggle(isOn: $draft.usesGit) {
                            Text(paletteText("Git repository")).font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .toggleStyle(.switch)
                        .accessibilityIdentifier("palette-new-git")
                        Text(verbatim: NewProjectText.gitNote(draft.usesGit))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("palette-new-git-note")
                    }
                }
                .disabled(draft.isCreating)
                .padding(geometry.formPadding)
            }
            Divider()
            HStack(spacing: Spacing.m) {
                failure
                Spacer()
                if draft.isCreating { ProgressView().controlSize(.small) }
                Button(paletteText("Create")) { Task { await draft.commit() } }
                    .disabled(!draft.canCreate)
                    .accessibilityIdentifier("palette-new-create")
            }
            .padding(.horizontal, Spacing.l)
            .padding(.vertical, Spacing.s)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: draft.failure)
        .task { await draft.start() }
        // In a first `.task` a focus write is dropped while the page is still coming in.
        .onAppear {
            #if os(iOS)
            // Not over a name already there: the keyboard would hide Create as the location picker goes away.
            guard draft.name.isEmpty else { return }
            #endif
            Task { nameFocused = true }
        }
    }

    private func openPicker() {
        #if os(iOS)
        nameFocused = false // else the keyboard is back with the form (`onAppear`)
        #endif
        chooseLocation(draft.makePicker())
    }

    @ViewBuilder private var failure: some View {
        if let failure = draft.failure {
            VStack(alignment: .leading, spacing: Spacing.xs) {
                if let title = failure.title { Text(verbatim: title).fontWeight(.semibold) }
                Text(verbatim: failure.explanation)
            }
            .foregroundStyle(.statusError)
            .fixedSize(horizontal: false, vertical: true)
            // One element with a spelled-out label, so its id and text are on the same one.
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: failure.summary))
            .accessibilityAddTraits(.isStaticText)
            .accessibilityIdentifier("palette-new-failure")
            .transition(.opacity)
        }
    }
}
