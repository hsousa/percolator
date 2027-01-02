import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// Add Project's Clone tab (#1726). Draws `CloneDraft`; ↵ is the palette's (`PaletteModel.handle`).
struct CloneView: View {
    @Bindable var draft: CloneDraft
    /// Another space was picked (`AddProjectDraft.choose(space:)`).
    let chooseSpace: @MainActor (SpaceID) -> Void
    /// Opens the location picker over the form.
    let chooseLocation: @MainActor (LocationPickerModel) -> Void
    @FocusState private var addressFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.paletteGeometry) private var geometry

    var body: some View {
        Group {
            switch draft.screen {
            case .form: form
            case .running(let clone): running(clone)
            case .failed(let clone): failed(clone)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: screenID)
        .task { await draft.start() }
    }

    /// Progress isn't a change of screen.
    private var screenID: String {
        switch draft.screen {
        case .form: "form"
        case .running(let clone): "running-\(clone.id)"
        case .failed(let clone): "failed-\(clone.id)"
        }
    }

    // MARK: Form

    private var form: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: Spacing.l) {
                    VStack(alignment: .leading, spacing: Spacing.xs) {
                        Text(paletteText("Repository")).font(.callout).foregroundStyle(.secondary)
                        TextField(paletteText("Repository"), text: $draft.address, prompt: Text(paletteText("Git URL or owner/repo")))
                            .textFieldStyle(.roundedBorder)
                            .autocorrectionDisabled()
                            #if os(iOS)
                            .textInputAutocapitalization(.never)
                            .keyboardType(.URL)
                            .submitLabel(.go)
                            .onSubmit { Task { await draft.commit() } }
                            #endif
                            .focused($addressFocused)
                            .accessibilityIdentifier("palette-clone-address")
                        let hint = draft.hint
                        Text(verbatim: hint.text)
                            .font(.callout)
                            .foregroundStyle(hint.isProblem ? AnyShapeStyle(.statusError) : AnyShapeStyle(.secondary))
                            .lineLimit(2)
                            .truncationMode(.middle)
                            .accessibilityIdentifier("palette-clone-hint")
                    }
                    PlacementRows(
                        placement: draft.placement, check: draft.destination, hostName: draft.hostName, idPrefix: "palette-clone",
                        chooseSpace: chooseSpace, chooseLocation: openPicker)
                        .disabled(draft.isStarting)
                    Text(verbatim: CloneText.signInNote(hostName: draft.hostName, isLocal: draft.isLocal))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("palette-clone-note")
                }
                .padding(geometry.formPadding)
            }
            Divider()
            HStack(spacing: Spacing.m) {
                refusal
                Spacer()
                if draft.isStarting { ProgressView().controlSize(.small) }
                Button(paletteText("Clone")) { Task { await draft.commit() } }
                    .disabled(!draft.canClone)
                    .accessibilityIdentifier("palette-clone-start")
            }
            .padding(.horizontal, Spacing.l)
            .padding(.vertical, Spacing.s)
        }
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: draft.refusal)
        // In a first `.task` a focus write is dropped while the page is still coming in.
        .onAppear {
            #if os(iOS)
            // Not over an address already there: the keyboard would hide where it goes, and the Clone button for good when
            // it comes up as the location picker goes away.
            guard draft.address.isEmpty else { return }
            #endif
            Task { addressFocused = true }
        }
    }

    private func openPicker() {
        #if os(iOS)
        addressFocused = false // else the keyboard is back with the form (`onAppear`)
        #endif
        chooseLocation(draft.makePicker())
    }

    @ViewBuilder private var refusal: some View {
        if let refusal = draft.refusal {
            Text(verbatim: refusal)
                .foregroundStyle(.statusError)
                .lineLimit(3)
                .accessibilityIdentifier("palette-clone-refusal")
                .transition(.opacity)
        }
    }

    // MARK: Running and failed

    private func running(_ clone: ProjectClone) -> some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            Text(paletteText("Cloning \(CloneText.title(clone))"))
                .font(.headline)
                .lineLimit(2)
                .truncationMode(.middle)
                .accessibilityIdentifier("palette-clone-title")
            ProgressView(value: CloneText.fraction(clone))
                .progressViewStyle(.linear)
                .accessibilityIdentifier("palette-clone-bar")
            HStack(spacing: Spacing.m) {
                Text(verbatim: CloneText.progress(clone))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("palette-clone-progress")
                Spacer()
                Button(paletteText("Clone Another")) { draft.cloneAnother() }
                    .accessibilityIdentifier("palette-clone-another")
                Button(paletteText("Cancel")) { Task { await draft.cancel(clone) } }
                    .disabled(clone.phase == .adding)
                    .accessibilityIdentifier("palette-clone-cancel")
            }
            Text(verbatim: CloneText.closing(space: draft.spaceName(of: clone)))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("palette-clone-closing")
            refusal
        }
        .padding(.horizontal, Spacing.xl)
        .padding(.vertical, Spacing.xl * 2)
    }

    private func failed(_ clone: ProjectClone) -> some View {
        let failure = CloneText.failure(clone, hostName: draft.hostName, isLocal: draft.isLocal)
        return ScrollView {
            VStack(alignment: .leading, spacing: Spacing.m) {
                Text(verbatim: failure.title)
                    .font(.headline)
                    .accessibilityIdentifier("palette-clone-failure")
                Text(verbatim: failure.explanation)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("palette-clone-failure-explanation")
                if !failure.commands.isEmpty {
                    Text(verbatim: failure.commands.joined(separator: "\n"))
                        .monospaced()
                        .textSelection(.enabled)
                        .padding(Spacing.m)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.fill.tertiary, in: RoundedRectangle(cornerRadius: Spacing.s))
                        .accessibilityIdentifier("palette-clone-failure-commands")
                }
                if let detail = failure.detail {
                    Text(verbatim: detail)
                        .font(.callout.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .accessibilityIdentifier("palette-clone-failure-detail")
                }
                Text(verbatim: failure.leftover).foregroundStyle(.secondary)
                    .accessibilityIdentifier("palette-clone-failure-leftover")
                refusal
                HStack(spacing: Spacing.m) {
                    Button(paletteText("Try Again")) { Task { await draft.commit() } }
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("palette-clone-retry")
                    Button(paletteText("Back")) { Task { await draft.dismiss(clone) } }
                        .accessibilityIdentifier("palette-clone-dismiss")
                    if draft.isStarting { ProgressView().controlSize(.small) }
                }
                .disabled(draft.isStarting)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Spacing.xl)
        }
    }
}

/// Where a cloned or new project goes, in every form that makes its folder (#1726, #368): its space, its location (a button
/// to the location picker), what the host says about it and what it warns about. Ids: `<idPrefix>-space`, `-location`,
/// `-destination`, `-risk`.
public struct PlacementRows: View {
    let placement: ProjectPlacement
    let check: PlacementCheck
    let hostName: String
    let idPrefix: String
    /// Long paths are cut in a form; never in a request card.
    let truncates: Bool
    let chooseSpace: @MainActor (SpaceID) -> Void
    let chooseLocation: @MainActor () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(
        placement: ProjectPlacement, check: PlacementCheck, hostName: String, idPrefix: String, truncates: Bool = true,
        chooseSpace: @escaping @MainActor (SpaceID) -> Void, chooseLocation: @escaping @MainActor () -> Void
    ) {
        self.placement = placement
        self.check = check
        self.hostName = hostName
        self.idPrefix = idPrefix
        self.truncates = truncates
        self.chooseSpace = chooseSpace
        self.chooseLocation = chooseLocation
    }

    public var body: some View {
        let status = check.status(hostName: hostName)
        VStack(alignment: .leading, spacing: Spacing.m) {
            if !placement.choices.isEmpty {
                row(paletteText("Space")) {
                    SpaceMenu(spaces: placement.choices, selection: placement.space, accessibilityID: "\(idPrefix)-space", choose: chooseSpace)
                }
            }
            row(paletteText("Location")) {
                Button(action: chooseLocation) {
                    HStack(spacing: Spacing.xs) {
                        Text(verbatim: placement.location.map { HostBrowserModel.displayPath($0, home: placement.home ?? check.answer?.home ?? "") } ?? "…")
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Image(systemName: "chevron.right").imageScale(.small).foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .help(Text(verbatim: paletteText("Choose another folder")))
                .accessibilityIdentifier("\(idPrefix)-location")
            }
            if let status {
                Text(verbatim: status.text)
                    .font(.callout)
                    .foregroundStyle(status.isProblem ? AnyShapeStyle(.statusError) : AnyShapeStyle(.secondary))
                    .lineLimit(truncates ? 2 : nil)
                    .truncationMode(.middle)
                    .accessibilityIdentifier("\(idPrefix)-destination")
                    .transition(.opacity)
            }
            FolderRiskNote(risk: check.risk, accessibilityID: "\(idPrefix)-risk")
        }
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: status)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: check.risk)
        // The space moves the location until the person chose one.
        .onChange(of: placement.location) { check.update(name: check.name) }
    }

    private func row(_ title: String, @ViewBuilder _ value: () -> some View) -> some View {
        HStack(spacing: Spacing.m) {
            Text(verbatim: title).font(.callout).foregroundStyle(.secondary)
            Spacer()
            value()
        }
    }
}

/// Add Project's ways in (`AddProjectDraft.tabs`). Nothing with a daemon that only takes a folder.
public struct AddProjectTabs: View {
    @Bindable var draft: AddProjectDraft
    @Environment(\.paletteGeometry) private var geometry

    public init(draft: AddProjectDraft) { self.draft = draft }

    public var body: some View {
        if draft.tabs.count > 1 {
            Picker(selection: $draft.tab) {
                ForEach(draft.tabs, id: \.self) { Text(verbatim: $0.title).tag($0) }
            } label: {
                EmptyView()
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize(horizontal: geometry.choiceStyle == .compact, vertical: true)
            .accessibilityIdentifier("palette-add-project-tabs")
        }
    }
}
