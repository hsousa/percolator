import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// New Space / Edit Space (#1582, the Mac's form): name, colour and symbol. Without a symbol the icon is the name's
/// first letter. A refusal shows inline and the sheet stays.
struct SpaceFormSheet: View {
    let request: SpaceFormRequest
    let store: DaemonStore
    /// Saved (with the new space's id): closes the form, if it is still up.
    let saved: (SpaceID?) -> Void
    @State private var name: String
    @State private var icon: SpaceIcon
    @State private var color: SpaceColor
    @State private var edited = false
    @State private var isSaving = false
    @State private var errorMessage: String?
    @FocusState private var nameFocused: Bool
    @ScaledMetric(relativeTo: .body) private var swatchSize: CGFloat = 28
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(request: SpaceFormRequest, store: DaemonStore, saved: @escaping (SpaceID?) -> Void) {
        self.request = request
        self.store = store
        self.saved = saved
        _name = State(initialValue: request.space?.name ?? "")
        _icon = State(initialValue: request.space?.icon ?? .letter)
        _color = State(initialValue: request.space?.color ?? SpaceForm.suggestedColor(in: store.sidebar))
    }

    private var symbol: String? { if case .symbol(let name) = icon { name } else { nil } }

    var body: some View {
        let problem = SpaceForm.problem(name, for: request, in: store.sidebar)
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: Spacing.m) {
                        SpaceMarkView(mark: SpaceMark(icon: icon, name: name))
                            .foregroundStyle(color.color)
                            .padding(Spacing.s)
                            .frame(minWidth: 36, minHeight: 36)
                            .background(color.color.opacity(0.17), in: .rect(cornerRadius: 8))
                            .accessibilityHidden(true)
                        TextField("Name", text: $name, prompt: Text("Space name"))
                            .focused($nameFocused)
                            .submitLabel(.done)
                            .onSubmit(save)
                            .accessibilityIdentifier("space-name-field")
                    }
                    if let message = SpaceForm.message(for: problem, edited: edited) ?? errorMessage {
                        Text(message)
                            .font(.footnote)
                            .foregroundStyle(.statusError)
                            .transition(.opacity)
                            .accessibilityIdentifier("space-form-problem")
                    }
                }
                Section("Color") {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: max(44, swatchSize + 12)))]) {
                        ForEach(SpaceColor.allCases, id: \.self) { swatch($0) }
                    }
                }
                Section("Icon") {
                    Button("Use First Letter") { icon = .letter }
                        .disabled(icon == .letter)
                        .accessibilityIdentifier("space-icon-letter")
                    SymbolGrid(current: symbol) { icon = .symbol($0) }
                }
            }
            .animation(Motion.toggle(reduceMotion: reduceMotion), value: problem)
            .animation(Motion.toggle(reduceMotion: reduceMotion), value: errorMessage)
            .scrollDismissesKeyboard(.immediately)
            .navigationTitle(request.space == nil ? "New Space" : "Edit Space")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", systemImage: "xmark", role: .cancel) { dismiss() }
                        .accessibilityIdentifier("space-form-cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(request.space == nil ? "Create" : "Save", systemImage: "checkmark", role: .confirm, action: save)
                        .disabled(problem != nil || isSaving)
                        .accessibilityIdentifier("space-form-save")
                }
            }
        }
        .onChange(of: name) {
            edited = true
            errorMessage = nil
        }
        // A new space needs a name first; an edit may be about the look.
        .onAppear { nameFocused = request.space == nil }
    }

    private func swatch(_ value: SpaceColor) -> some View {
        Button { color = value } label: {
            Circle().fill(value.color)
                .frame(width: swatchSize, height: swatchSize)
                .padding(Spacing.xs)
                .overlay { if value == color { Circle().strokeBorder(value.color, lineWidth: 2) } }
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: value.name))
        .accessibilityAddTraits(value == color ? .isSelected : [])
        .accessibilityIdentifier("space-color-\(value.rawValue)")
    }

    private func save() {
        guard !isSaving, SpaceForm.problem(name, for: request, in: store.sidebar) == nil else { return }
        isSaving = true
        Task {
            defer { isSaving = false }
            do {
                saved(try await SpaceForm.save(request, name: name, icon: icon, color: color, store: store))
            } catch {
                errorMessage = ErrorMessage.text(for: error)
            }
        }
    }
}

/// Remove Space's question (#1582, the Mac's): one choice for all its projects. Counts follow the store while it is
/// open; the answer carries what was shown. The sheet stays while the removal runs and says why the space was kept.
struct RemoveSpaceSheet: View {
    let space: SpaceID
    let store: DaemonStore
    let prompts: SpacePrompts
    /// Refused after the sheet went.
    let showError: @MainActor (String) -> Void
    @State private var removesProjects = false
    @State private var destination: SpaceID?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // The answered question while it is carried out: the counts don't run down under it.
        let answered = prompts.removals[space]
        // Nil only while the sheet goes: `SpacePrompts.layoutChanged` closes it.
        if let confirmation = answered ?? RemoveSpaceConfirmation(space: space, store: store) {
            NavigationStack { form(confirmation) }
                .presentationDetents([.medium, .large])
        }
    }

    private func form(_ confirmation: RemoveSpaceConfirmation) -> some View {
        // A picked space that went meanwhile gives way to the neighbour.
        let target = confirmation.destinations.first { $0.id == destination }?.id ?? confirmation.defaultDestination
        return Form {
            Section {
                Picker("Projects", selection: $removesProjects) {
                    Text("Move projects to another space").tag(false)
                    Text("Remove projects from Percolator").tag(true)
                }
                .pickerStyle(.inline)
                .labelsHidden()
                if !removesProjects {
                    Picker("Move to", selection: Binding(get: { target }, set: { destination = $0 })) {
                        ForEach(confirmation.destinations) { Text(verbatim: $0.name).tag($0.id) }
                    }
                    .accessibilityIdentifier("remove-space-destination")
                }
            } header: {
                Text(confirmation.summary)
                    .textCase(nil)
                    .accessibilityIdentifier("remove-space-summary")
            } footer: {
                if removesProjects { Text(confirmation.removalDetail).accessibilityIdentifier("remove-space-detail") }
            }
            Section {
                Button(removesProjects ? "Remove Space and Projects" : "Remove Space", role: removesProjects ? .destructive : nil) {
                    answer(confirmation, removesProjects ? .removeProjects : .move(into: target))
                }
                .accessibilityIdentifier("remove-space-confirm")
            } footer: {
                if let error = prompts.removalError {
                    Text(error).foregroundStyle(.statusError).accessibilityIdentifier("remove-space-error")
                }
            }
        }
        .disabled(prompts.removals[space] != nil)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: removesProjects)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: prompts.removalError)
        .navigationTitle(confirmation.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel", systemImage: "xmark", role: .cancel) { prompts.sheet = nil }
                    .accessibilityIdentifier("remove-space-cancel")
            }
        }
    }

    private func answer(_ confirmation: RemoveSpaceConfirmation, _ choice: RemoveSpaceFlow.Choice) {
        Task { await prompts.remove(confirmation, choice: choice, in: store, showError: showError) }
    }
}
