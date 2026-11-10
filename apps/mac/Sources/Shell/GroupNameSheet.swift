import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// What the New Group / Rename Group sheet does (#304).
struct GroupNameRequest: Identifiable, Hashable {
    enum Mode: Hashable {
        /// A new group, moving `project` into it when one is given.
        case create(project: ProjectID?)
        /// Renames group `id`, which is called `current` now.
        case rename(GroupID, current: String)
    }

    let id = UUID()
    let mode: Mode

    /// True once what it names is gone (removed here or by another client): a rename's group, or the project a create
    /// would move in. The sheet then closes instead of sending a request the daemon refuses.
    func isStale(groups: [GroupID], projects: [ProjectID]) -> Bool {
        switch mode {
        case .create(let project): project.map { !projects.contains($0) } ?? false
        case .rename(let group, _): !groups.contains(group)
        }
    }
}

/// The New Group / Rename Group name rules (#304), mirroring the daemon's: a name is trimmed, may not be empty, and may
/// not equal another group's name ignoring case (a rename may keep its own name in another case). Pure.
enum GroupNameRules {
    enum Problem: Equatable {
        case empty
        case duplicate
    }

    /// The groups' names in `layout`.
    static func names(in layout: SidebarLayout, excluding excluded: GroupID? = nil) -> [String] {
        layout.entries.compactMap { entry in
            if case .group(let group) = entry, group.id != excluded { group.name } else { nil }
        }
    }

    /// Why `name` can't be used, nil when it can. `existing` are the other groups' names.
    static func problem(_ name: String, existing: [String]) -> Problem? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .empty }
        let key = trimmed.lowercased()
        return existing.contains { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == key } ? .duplicate : nil
    }

    /// The inline message for `problem`; an empty name says nothing until the field was edited (`edited`).
    static func message(for problem: Problem?, edited: Bool) -> String? {
        switch problem {
        case .empty: edited ? String(localized: "Enter a name for the group.") : nil
        case .duplicate: String(localized: "A group with this name already exists.")
        case nil: nil
        }
    }

    /// The top-level index a new group containing `project` takes: where the project (or its group) is now; nil = the end.
    ///
    /// `layout` is the daemon's effective layout; the op indexes the manual order. Under Manual they agree. Under
    /// Alphabetical group entries keep their manual slots, so a grouped project's index (its group's) is exact and the new
    /// group lands right before that group. A loose project's manual slot is unknown here (the daemon sends only the
    /// sorted layout): the new group still shows in the slot the project showed in (groups keep their slots), but a group
    /// between the project's manual and shown slot moves by one. Accepted: nothing is lost or misfiled.
    static func insertionIndex(for project: ProjectID?, in layout: SidebarLayout) -> Int? {
        guard let project else { return nil }
        return layout.entries.firstIndex { entry in
            switch entry {
            case .project(let id): id == project
            case .group(let group): group.projectIDs.contains(project)
            }
        }
    }
}

/// New Group / Rename Group (#304): one name field, Cancel and Create (Rename for a rename). Create stays disabled with
/// an inline message for an empty or duplicate name; a refusal shows the daemon's text and keeps the sheet open.
struct GroupNameSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let request: GroupNameRequest
    let host: HostScope
    @State private var name: String
    @State private var edited = false
    @State private var isSaving = false
    @State private var errorMessage: String?
    @FocusState private var nameFocused: Bool

    init(request: GroupNameRequest, host: HostScope) {
        self.request = request
        self.host = host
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
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let store = host.store
        isSaving = true
        Task {
            defer { isSaving = false }
            do {
                switch request.mode {
                case .create(let project):
                    let index = GroupNameRules.insertionIndex(for: project, in: store.sidebar)
                    _ = try await store.createGroup(name: trimmed, containing: project.map { [$0] } ?? [], at: index)
                case .rename(let id, _):
                    _ = try await store.applySidebar([.renameGroup(id, name: trimmed)])
                }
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
