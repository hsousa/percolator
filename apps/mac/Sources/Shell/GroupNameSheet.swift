import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// New Group / Rename Group (#304): one name field, Cancel and Create (Rename for a rename). Create stays disabled with
/// an inline message for an empty or duplicate name; a refusal shows the daemon's text and keeps the sheet open.
struct GroupNameSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let request: GroupNameRequest
    let host: HostScope
    /// Where an empty new group goes: the window's space.
    let space: SpaceID?
    @State private var name: String
    @State private var edited = false
    @State private var isSaving = false
    @State private var errorMessage: String?
    @FocusState private var nameFocused: Bool

    init(request: GroupNameRequest, host: HostScope, space: SpaceID?) {
        self.request = request
        self.host = host
        self.space = space
        if case .rename(_, let current) = request.mode {
            self._name = State(initialValue: current)
        } else {
            self._name = State(initialValue: "")
        }
    }

    private var isRename: Bool { if case .rename = request.mode { true } else { false } }

    private var problem: GroupNameRules.Problem? {
        let excluded: GroupID? = if case .rename(let id, _) = request.mode { id } else { nil }
        return GroupNameRules.problem(name, existing: GroupNameRules.names(in: host.store.sidebar, excluding: excluded))
    }

    /// "<project> will be moved into it." for a group made from a project's menu.
    private var note: String? {
        guard case .create(let project?) = request.mode,
              let found = host.store.projects.first(where: { $0.id == project }) else { return nil }
        return String(localized: "\(found.name) will be moved into it.")
    }

    var body: some View {
        let problem = problem
        Form {
            Section {
                TextField("Name", text: $name, prompt: Text("Group name"))
                    .focused($nameFocused)
                    .onSubmit(save)
                    .accessibilityIdentifier("group-name-field")
                if let message = GroupNameRules.message(for: problem, edited: edited) {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.statusError)
                        .transition(.opacity)
                        .accessibilityIdentifier("group-name-problem")
                }
            } footer: {
                if let note {
                    Text(note).font(.caption).foregroundStyle(.secondary)
                }
            }
            if let errorMessage {
                Text(errorMessage)
                    .foregroundStyle(.statusError)
                    .transition(.opacity)
                    .accessibilityIdentifier("group-name-error")
            }
        }
        .formStyle(.grouped)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: problem)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: errorMessage)
        .onChange(of: name) {
            edited = true
            errorMessage = nil
        }
        .defaultFocus($nameFocused, true)
        .frame(width: 360)
        .navigationTitle(isRename ? "Rename Group" : "New Group")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
                    .accessibilityIdentifier("group-name-cancel")
            }
            ToolbarItem(placement: .confirmationAction) {
                Button(isRename ? "Rename" : "Create", action: save)
                    .disabled(problem != nil || isSaving)
                    .accessibilityIdentifier("group-name-create")
            }
        }
    }

    private func save() {
        guard problem == nil, !isSaving else { return }
        let store = host.store, request = request, name = name
        isSaving = true
        Task {
            defer { isSaving = false }
            do {
                try await GroupNameRules.save(request, name: name, space: space, store: store)
                dismiss()
            } catch {
                errorMessage = ErrorMessage.text(for: error)
            }
        }
    }
}

/// Rename Project… (#304, sidebar project menu): the project's display name (`project.rename`, which also renames its
/// Home). Return saves, Esc cancels; a refusal shows inline and the sheet stays open.
struct RenameProjectSheet: View {
    @Environment(\.dismiss) private var dismiss
    let project: Project
    let host: HostScope
    @State private var name: String
    @State private var isSaving = false
    @State private var errorMessage: String?
    @FocusState private var nameFocused: Bool

    init(project: Project, host: HostScope) {
        self.project = project
        self.host = host
        self._name = State(initialValue: project.name)
    }

    /// A non-empty trimmed name other than the current one.
    nonisolated static func canSave(_ name: String, current: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && trimmed != current
    }

    var body: some View {
        Form {
            TextField("Name", text: $name)
                .focused($nameFocused)
                .onSubmit(save)
                .accessibilityIdentifier("rename-project-name")
            if let errorMessage {
                Text(errorMessage)
                    .foregroundStyle(.statusError)
                    .accessibilityIdentifier("rename-project-error")
            }
        }
        .formStyle(.grouped)
        .onChange(of: name) { errorMessage = nil }
        .defaultFocus($nameFocused, true)
        .frame(width: 360)
        .navigationTitle("Rename Project")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
                    .accessibilityIdentifier("rename-project-cancel")
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Rename", action: save)
                    .disabled(!Self.canSave(name, current: project.name) || isSaving)
                    .accessibilityIdentifier("rename-project-save")
            }
        }
    }

    private func save() {
        guard Self.canSave(name, current: project.name), !isSaving else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        isSaving = true
        Task {
            defer { isSaving = false }
            do {
                _ = try await host.store.renameProject(project.id, name: trimmed)
                dismiss()
            } catch {
                errorMessage = ErrorMessage.text(for: error)
            }
        }
    }
}
