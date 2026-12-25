import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// New Space / Edit Space (#1580): name, symbol and colour. Without a symbol the icon is the name's first letter. A
/// refusal shows inline and the sheet stays.
struct SpaceFormSheet: View {
    let request: SpaceFormRequest
    let scene: SceneModel
    let host: HostScope
    @State private var name: String
    @State private var icon: SpaceIcon
    @State private var color: SpaceColor
    @State private var edited = false
    @State private var isSaving = false
    @State private var errorMessage: String?
    @FocusState private var nameFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(request: SpaceFormRequest, scene: SceneModel, host: HostScope) {
        self.request = request
        self.scene = scene
        self.host = host
        _name = State(initialValue: request.space?.name ?? "")
        _icon = State(initialValue: request.space?.icon ?? .letter)
        _color = State(initialValue: request.space?.color ?? SpaceForm.suggestedColor(in: host.store.sidebar))
    }

    private var symbol: String? { if case .symbol(let name) = icon { name } else { nil } }

    var body: some View {
        let problem = SpaceForm.problem(name, for: request, in: host.store.sidebar)
        VStack(alignment: .leading, spacing: Spacing.l) {
            Text(request.space == nil ? "New Space" : "Edit Space").font(.headline)
            HStack(spacing: Spacing.m) {
                SpaceMarkView(mark: SpaceMark(icon: icon, name: name))
                    .foregroundStyle(color.color)
                    .frame(width: 32, height: 28)
                    .background(color.color.opacity(0.18), in: .rect(cornerRadius: 8))
                    .accessibilityHidden(true)
                TextField("Name", text: $name, prompt: Text("Space name"))
                    .textFieldStyle(.roundedBorder)
                    .focused($nameFocused)
                    .onSubmit(save)
                    .accessibilityIdentifier("space-name-field")
            }
            if let message = SpaceForm.message(for: problem, edited: edited) ?? errorMessage {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.statusError)
                    .transition(.opacity)
                    .accessibilityIdentifier("space-form-problem")
            }
            SymbolGrid(current: symbol) { icon = .symbol($0) }
            Button("Use First Letter") { icon = .letter }
                .disabled(icon == .letter)
                .accessibilityIdentifier("space-icon-letter")
            HStack(spacing: Spacing.m) {
                ForEach(SpaceColor.allCases, id: \.self) { swatch($0) }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Color")
            HStack {
                Spacer()
                Button("Cancel") { scene.spaceForm = nil }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("space-form-cancel")
                Button(request.space == nil ? "Create" : "Save", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(problem != nil || isSaving)
                    .accessibilityIdentifier("space-form-save")
            }
        }
        .padding(Spacing.xl)
        .frame(width: 270)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: problem)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: errorMessage)
        .onChange(of: name) {
            edited = true
            errorMessage = nil
        }
        .defaultFocus($nameFocused, true)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("space-form")
    }

    private func swatch(_ value: SpaceColor) -> some View {
        Button { color = value } label: {
            Circle().fill(value.color)
                .frame(width: 22, height: 22)
                .padding(3)
                .overlay { if value == color { Circle().strokeBorder(value.color, lineWidth: 2) } }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(value.name)
        .accessibilityLabel(Text(verbatim: value.name))
        .accessibilityValue(value == color ? "selected" : "")
        .accessibilityIdentifier("space-color-\(value.rawValue)")
    }

    private func save() {
        let store = host.store
        guard !isSaving, SpaceForm.problem(name, for: request, in: store.sidebar) == nil else { return }
        isSaving = true
        Task {
            defer { isSaving = false }
            do {
                let created = try await SpaceForm.save(request, name: name, icon: icon, color: color, store: store)
                // Closed or replaced meanwhile (a host switch): nothing here to show it in.
                guard scene.spaceForm?.id == request.id else { return }
                scene.spaceForm = nil
                if let created { scene.showSpace(created, in: store) }
            } catch {
                errorMessage = ErrorMessage.text(for: error)
            }
        }
    }
}

/// Remove Space's question (#1580): one choice for all its projects. Counts follow the store while it is open; the
/// answer carries what was shown.
struct RemoveSpaceSheet: View {
    let space: SpaceID
    let scene: SceneModel
    let host: HostScope
    @State private var removesProjects = false
    @State private var destination: SpaceID?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // Nil only while the sheet goes: `SceneModel.spacesChanged` closes it.
        if let confirmation = RemoveSpaceConfirmation(space: space, store: host.store) {
            content(confirmation)
        }
    }

    private func content(_ confirmation: RemoveSpaceConfirmation) -> some View {
        // A picked space that went meanwhile gives way to the neighbour.
        let target = confirmation.destinations.first { $0.id == destination }?.id ?? confirmation.defaultDestination
        return VStack(alignment: .leading, spacing: Spacing.l) {
            Text(confirmation.title).font(.headline)
            Text(confirmation.summary).foregroundStyle(.secondary).accessibilityIdentifier("remove-space-summary")
            Picker("Projects", selection: $removesProjects) {
                Text("Move projects to another space").tag(false)
                Text("Remove projects from Percolator").tag(true)
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()
            .accessibilityIdentifier("remove-space-choice")
            if removesProjects {
                Text(confirmation.removalDetail)
                    .fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("remove-space-detail")
            } else {
                Picker("Move to", selection: Binding(get: { target }, set: { destination = $0 })) {
                    ForEach(confirmation.destinations) { Text(verbatim: $0.name).tag($0.id) }
                }
                .accessibilityIdentifier("remove-space-destination")
            }
            HStack {
                Spacer()
                Button("Cancel") { scene.removingSpace = nil }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("remove-space-cancel")
                Button(removesProjects ? "Remove Space and Projects" : "Remove Space", role: removesProjects ? .destructive : nil) {
                    answer(confirmation, removesProjects ? .removeProjects : .move(into: target))
                }
                // Return never removes projects.
                .keyboardShortcut(removesProjects ? nil : .defaultAction)
                .accessibilityIdentifier("remove-space-confirm")
            }
        }
        .padding(Spacing.xl)
        .frame(width: 380)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: removesProjects)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("remove-space")
    }

    private func answer(_ confirmation: RemoveSpaceConfirmation, _ choice: RemoveSpaceFlow.Choice) {
        guard scene.removingSpace == space else { return }
        scene.removingSpace = nil
        Task { await scene.removeSpace(confirmation, choice: choice, in: host.store) }
    }
}
