import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// The sessions list's sort menu (#509, the Mac's `SidebarSortMenu`): Projects Manual / Alphabetical, Sessions Manual /
/// Recent Activity, checkmarks from `store.sidebar`. A choice sends `sidebar.apply`; the checkmark follows the daemon's
/// `sidebar` event. The button fills while either sort isn't Manual (a drag that's off then has a visible cause).
struct SidebarSortMenu: View {
    let store: DaemonStore
    let apply: ([SidebarOp]) -> Void

    var body: some View {
        let layout = store.sidebar
        let sorted = layout.projectSort != .manual || layout.sessionSort != .manual
        Menu {
            Section("Projects") {
                choice("Manual", isOn: layout.projectSort == .manual, op: .setProjectSort(.manual))
                choice("Alphabetical", isOn: layout.projectSort == .alphabetical, op: .setProjectSort(.alphabetical))
            }
            Section("Sessions") {
                choice("Manual", isOn: layout.sessionSort == .manual, op: .setSessionSort(.manual))
                choice("Recent Activity", isOn: layout.sessionSort == .recentActivity, op: .setSessionSort(.recentActivity))
            }
        } label: {
            Label("Sort", systemImage: sorted ? "arrow.up.arrow.down.circle.fill" : "arrow.up.arrow.down")
        }
        // Toolbar buttons drop `accessibilityValue`: the state rides the label.
        .accessibilityLabel(sorted ? Text("Sort, sorted") : Text("Sort"))
        .accessibilityIdentifier("sidebar-sort-menu")
    }

    private func choice(_ title: LocalizedStringKey, isOn: Bool, op: SidebarOp) -> some View {
        Toggle(title, isOn: Binding(get: { isOn }, set: { if $0, !isOn { apply([op]) } }))
    }
}

/// New Group / Rename Group (#509, the Mac's `GroupNameSheet`): one name field, Cancel and Create (Rename for a rename).
/// Create stays disabled with an inline message for an empty or duplicate name (`GroupNameRules`); a refusal shows the
/// daemon's text and keeps the sheet open. Return saves.
struct GroupNameSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let request: GroupNameRequest
    let store: DaemonStore
    /// Where an empty new group goes (#1582): the shown space.
    let space: SpaceID?
    @State private var name: String
    @State private var edited = false
    @State private var isSaving = false
    @State private var errorMessage: String?
    @FocusState private var nameFocused: Bool

    init(request: GroupNameRequest, store: DaemonStore, space: SpaceID?) {
        self.request = request
        self.space = space
        self.store = store
        if case .rename(_, let current) = request.mode {
            _name = State(initialValue: current)
        } else {
            _name = State(initialValue: "")
        }
    }

    private var isRename: Bool { if case .rename = request.mode { true } else { false } }

    private var problem: GroupNameRules.Problem? {
        let excluded: GroupID? = if case .rename(let id, _) = request.mode { id } else { nil }
        return GroupNameRules.problem(name, existing: GroupNameRules.names(in: store.sidebar, excluding: excluded))
    }

    /// "<project> will be moved into it." for a group made from a project's menu.
    private var note: String? {
        guard case .create(let project?) = request.mode, let found = store.projects.first(where: { $0.id == project }) else { return nil }
        return String(localized: "\(found.name) will be moved into it.")
    }

    var body: some View {
        let problem = problem
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $name, prompt: Text("Group name"))
                        .focused($nameFocused)
                        .submitLabel(.done)
                        .onSubmit(save)
                        .accessibilityIdentifier("group-name-field")
                    if let message = GroupNameRules.message(for: problem, edited: edited) {
                        Text(message)
                            .font(.footnote)
                            .foregroundStyle(.statusError)
                            .transition(.opacity)
                            .accessibilityIdentifier("group-name-problem")
                    }
                } footer: {
                    if let note { Text(note) }
                }
                if let errorMessage {
                    Text(errorMessage)
                        .foregroundStyle(.statusError)
                        .transition(.opacity)
                        .accessibilityIdentifier("group-name-error")
                }
            }
            .animation(Motion.toggle(reduceMotion: reduceMotion), value: problem)
            .animation(Motion.toggle(reduceMotion: reduceMotion), value: errorMessage)
            .navigationTitle(isRename ? "Rename Group" : "New Group")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", systemImage: "xmark", role: .cancel) { dismiss() }
                        .accessibilityIdentifier("group-name-cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isRename ? "Rename" : "Create", systemImage: "checkmark", role: .confirm, action: save)
                        .disabled(problem != nil || isSaving)
                        .accessibilityIdentifier("group-name-create")
                }
            }
        }
        .onChange(of: name) {
            edited = true
            errorMessage = nil
        }
        // `defaultFocus` leaves a sheet's field unfocused on iOS: focus it once it shows, keyboard up.
        .onAppear { nameFocused = true }
        .presentationDetents([.medium])
    }

    private func save() {
        guard problem == nil, !isSaving else { return }
        let store = store, request = request, name = name, space = space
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

/// What the list's organizing controls do (#509): every change is one `sidebar.apply` through `apply` (refusals go to the
/// list's alert), names go through the group sheet, Add Project… through the palette.
struct SidebarOrganizeActions {
    let apply: ([SidebarOp]) -> Void
    let nameGroup: (GroupNameRequest) -> Void
    let addProject: (GroupID) -> Void
}

/// A group header's long-press items, as the Mac's group menu (#304): Add Project…, New Group…, Rename Group…, Delete
/// Group (no confirmation: the projects stay, ungrouped, where the group was).
struct GroupMenuItems: View {
    let header: SidebarModel.GroupHeader
    let layout: SidebarLayout
    let actions: SidebarOrganizeActions

    var body: some View {
        Button("Add Project…", systemImage: "plus") { actions.addProject(header.id) }
            .accessibilityIdentifier("group-menu-add-project")
        Button("New Group…", systemImage: "folder.badge.plus") { actions.nameGroup(GroupNameRequest(mode: .create(project: nil))) }
            .accessibilityIdentifier("group-menu-new-group")
        MoveToSpaceItems(row: .group(header.id), layout: layout, actions: actions)
        Divider()
        Button("Rename Group…", systemImage: "pencil") {
            actions.nameGroup(GroupNameRequest(mode: .rename(header.id, current: header.name)))
        }
        .accessibilityIdentifier("group-menu-rename")
        Button("Delete Group", systemImage: "trash", role: .destructive) { actions.apply([.deleteGroup(header.id)]) }
            .accessibilityIdentifier("group-menu-delete")
    }
}

/// A project header's Move to Group ▸ (the Mac's `MoveToGroupMenu`): every group (the current one checked; choosing it
/// does nothing), New Group… (made with this project in it), Remove from Group while grouped.
struct MoveToGroupItems: View {
    let project: ProjectID
    let layout: SidebarLayout
    let actions: SidebarOrganizeActions

    var body: some View {
        let menu = MoveToGroupMenu(project: project, layout: layout)
        Menu {
            ForEach(menu.items) { item in
                Toggle(item.name, isOn: Binding(get: { item.isCurrent }, set: { _ in
                    actions.apply(MoveToGroupMenu.ops(moving: project, to: item.id, in: layout))
                }))
            }
            Divider()
            Button("New Group…", systemImage: "folder.badge.plus") { actions.nameGroup(GroupNameRequest(mode: .create(project: project))) }
                .accessibilityIdentifier("project-menu-new-group")
            if menu.offersRemove {
                Button("Remove from Group", systemImage: "folder.badge.minus") { actions.apply(MoveToGroupMenu.opsRemoving(project, in: layout)) }
                    .accessibilityIdentifier("project-menu-remove-from-group")
            }
        } label: {
            Label("Move to Group", systemImage: "folder")
        }
        .accessibilityIdentifier("project-menu-move-to-group")
    }
}

/// A project's or group's Move to Space ▸ (#1582, the Mac's): every space, its own checked; nothing with one space.
struct MoveToSpaceItems: View {
    let row: SidebarRowID
    let layout: SidebarLayout
    let actions: SidebarOrganizeActions

    var body: some View {
        let menu = MoveToSpaceMenu(moving: row, in: layout)
        if !menu.items.isEmpty {
            Menu {
                ForEach(menu.items) { item in
                    Toggle(item.name, isOn: Binding(get: { item.isCurrent }, set: { _ in
                        actions.apply(MoveToSpaceMenu.ops(moving: row, to: item.id, in: layout))
                    }))
                }
            } label: {
                Label("Move to Space", systemImage: "square.stack")
            }
            .accessibilityIdentifier("sidebar-menu-move-to-space")
        }
    }
}

/// Why a row can't be dragged now (`SidebarDrop.disabledHelp`), as the last line of its long-press menu (#509: no hover
/// help on iOS). Nothing while it can.
struct DragDisabledNote: View {
    let kind: SidebarDragPayload.Kind
    let layout: SidebarLayout

    var body: some View {
        if let help = SidebarDrop.disabledHelp(kind, in: layout) {
            Section {
                // Session rows move through their menu here, not by drag.
                Text(kind == .session ? String(localized: "Sessions are sorted by recent activity: choose Manual in the sort menu to move them.") : help)
                    .accessibilityIdentifier("sidebar-drag-disabled")
            }
        }
    }
}

/// Move Up / Move Down as a row's accessibility actions (#509): the reorder that needs no drag, per `SidebarMove`.
/// Offered while the row's kind can move (`movable`); the ops are worked out when one fires (a step at the end of its
/// run sends nothing), never per row on every list body.
struct SidebarMoveActions: ViewModifier {
    let id: SidebarRowID
    let movable: Bool
    let drag: SidebarRowDrag

    func body(content: Content) -> some View {
        content
            .accessibilityActions {
                if movable {
                    Button("Move Up") { move(.up) }
                    Button("Move Down") { move(.down) }
                }
            }
    }

    private func move(_ direction: SidebarMove.Direction) {
        drag.organize.apply(SidebarMove.ops(moving: id, direction, rows: drag.rows, layout: drag.layout))
    }
}

/// What a row needs to reorder (#509), one value per list body.
struct SidebarRowDrag {
    let layout: SidebarLayout
    /// The rows shown, in order (`SidebarRow.rows(of:)`).
    let rows: [SidebarDrop.Slot]
    /// Off while searching: the rows shown aren't the layout's.
    let enabled: Bool
    let organize: SidebarOrganizeActions
}

/// A row's reorder (#509): the List's long-press drag (`onMove`) for group and project headers while their kind can move
/// (`SidebarDrop.canDrag`, not searching), and Move Up / Move Down accessibility actions on every row. Long-press still shows the row's menu: moving the
/// finger instead lifts the row. Not a SwiftUI `.draggable` + drop destination as on the Mac: on iOS the List's
/// collection view takes every drop over its rows, so no row or List-level destination ever sees one.
struct SidebarRowMoving: ViewModifier {
    let id: SidebarRowID
    let drag: SidebarRowDrag

    func body(content: Content) -> some View {
        let kind = SidebarDragPayload(id: id).kind
        let movable = drag.enabled && SidebarDrop.canDrag(kind, in: drag.layout)
        content
            // Session rows don't drag yet: under `onMove` their lift never lands (their long-press menu has Move Up / Move
            // Down instead).
            .moveDisabled(!movable || kind == .session)
            .modifier(SidebarMoveActions(id: id, movable: movable, drag: drag))
    }
}

/// The projects and groups the host has now: the group sheet closes once what it names is gone (#509).
struct SidebarPresenceKey: Equatable {
    let projects: [ProjectID]
    let groups: [GroupID]

    @MainActor init(store: DaemonStore) {
        projects = store.projects.map(\.id)
        groups = store.sidebar.entries.compactMap { if case .group(let group) = $0 { group.id } else { nil } }
    }
}

/// A session row's Move Up / Move Down menu items (#509): its reorder while session rows can't be dragged, offered only
/// when the step moves something (`SidebarMove`: manual session sort, a sibling on that side).
struct SessionMoveItems: View {
    let id: SessionID
    let drag: SidebarRowDrag

    var body: some View {
        let up = drag.enabled ? SidebarMove.ops(moving: .session(id), .up, rows: drag.rows, layout: drag.layout) : []
        let down = drag.enabled ? SidebarMove.ops(moving: .session(id), .down, rows: drag.rows, layout: drag.layout) : []
        if !up.isEmpty || !down.isEmpty {
            Divider()
            if !up.isEmpty {
                Button("Move Up", systemImage: "arrow.up") { drag.organize.apply(up) }
                    .accessibilityIdentifier("session-menu-move-up")
            }
            if !down.isEmpty {
                Button("Move Down", systemImage: "arrow.down") { drag.organize.apply(down) }
                    .accessibilityIdentifier("session-menu-move-down")
            }
        }
    }
}
