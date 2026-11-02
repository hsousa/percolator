import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// Add Project (#208): browses the host's folders through the daemon (`host.browse`), the same on This Mac and remote
/// hosts. A folder that is already a project can't be added; Show It points at it instead.
struct AddProjectSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let host: HostScope
    /// The project added, or the existing one the person asked to see.
    let onChoose: (Project) -> Void
    @State private var model: HostBrowserModel
    @State private var isAdding = false
    @State private var addError: String?
    /// The places row picked last, so arrow keys can move from a folder's place row to its project-folder row.
    @State private var pickedPlace: PlaceTag?

    /// System Settings > Privacy & Security > Full Disk Access.
    private static let privacySettingsURL = URL(
        string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles"
    )!

    init(host: HostScope, onChoose: @escaping (Project) -> Void) {
        self.host = host
        self.onChoose = onChoose
        let store = host.store
        // Through `State(initialValue:)`: assigning the property itself in init doesn't replace the wrapper's initial
        // value (SDK 27's `@State` macro).
        self._model = State(initialValue: HostBrowserModel { path in try await store.browseHost(path: path) })
    }

    var body: some View {
        HStack(spacing: 0) {
            places.frame(width: 180)
            Divider()
            VStack(spacing: 0) {
                navigationBar
                Divider()
                folders
                Divider()
                footer
            }
        }
        .frame(width: 720, height: 470)
        .background { keyboardCommands }
        .interactiveDismissDisabled(isAdding)
        .task { await model.start() }
        .onChange(of: model.target) { addError = nil }
    }

    // MARK: Places

    /// Places selected by path: the one that is the folder shown is highlighted, picking one opens it.
    private var places: some View {
        List(selection: placeSelection) {
            if let directory = model.directory {
                Section(host.connection.name) {
                    ForEach(directory.places, id: \.self) { place in
                        let isHome = place == directory.home
                        placeRow(
                            isHome ? String(localized: "Home") : (place as NSString).lastPathComponent,
                            systemImage: isHome ? "house" : "folder", tag: .place(place)
                        )
                    }
                }
                if !directory.projectFolders.isEmpty {
                    Section("Project Folders") {
                        ForEach(directory.projectFolders, id: \.path) { folder in
                            placeRow(
                                HostBrowserModel.displayPath(folder.path, home: directory.home), systemImage: "folder",
                                tag: .projectFolder(folder.path), count: folder.count
                            )
                        }
                    }
                }
            }
        }
        .listStyle(.sidebar)
    }

    /// A row in the places list. A folder can be both a place and a project folder (~/Developer): its rows get
    /// distinct tags and ids.
    private enum PlaceTag: Hashable {
        case place(String)
        case projectFolder(String)

        var path: String {
            switch self {
            case .place(let path), .projectFolder(let path): path
            }
        }

        var accessibilityID: String {
            switch self {
            case .place(let path): "add-project-place-\(path)"
            case .projectFolder(let path): "add-project-folder-\(path)"
            }
        }
    }

    /// The shown folder's row (the one picked last, else its place row when it is both), and picking a row opens its
    /// folder.
    private var placeSelection: Binding<PlaceTag?> {
        Binding(
            get: {
                guard let directory = model.directory else { return nil }
                if let pickedPlace, pickedPlace.path == directory.path { return pickedPlace }
                if directory.places.contains(directory.path) { return .place(directory.path) }
                if directory.projectFolders.contains(where: { $0.path == directory.path }) {
                    return .projectFolder(directory.path)
                }
                return nil
            },
            set: { tag in
                guard let tag else { return }
                pickedPlace = tag
                Task { await model.open(tag.path) }
            }
        )
    }

    private func placeRow(_ title: String, systemImage: String, tag: PlaceTag, count: Int? = nil) -> some View {
        HStack {
            Label(title, systemImage: systemImage).lineLimit(1).truncationMode(.middle)
            Spacer()
            if let count { Text(count, format: .number).foregroundStyle(.secondary) }
        }
        // One element with a spelled-out label: `.combine` left a List row's label empty on macOS.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(count.map { $0 == 1 ? String(localized: "\(title), 1 project") : String(localized: "\(title), \($0) projects") } ?? title)
        .accessibilityIdentifier(tag.accessibilityID)
        .tag(tag)
    }

    // MARK: Navigation

    private var navigationBar: some View {
        HStack(spacing: 6) {
            ControlGroup {
                Button("Back", systemImage: "chevron.left") { Task { await model.goBack() } }
                    .disabled(!model.canGoBack)
                    .keyboardShortcut("[", modifiers: .command)
                    .accessibilityIdentifier("add-project-back")
                Button("Forward", systemImage: "chevron.right") { Task { await model.goForward() } }
                    .disabled(!model.canGoForward)
                    .keyboardShortcut("]", modifiers: .command)
                    .accessibilityIdentifier("add-project-forward")
            }
            .labelStyle(.iconOnly)
            .fixedSize()
            if let directory = model.directory {
                let crumbs = HostBrowserModel.crumbs(for: directory.path, home: directory.home)
                ForEach(crumbs, id: \.path) { crumb in
                    if crumb.path != crumbs.first?.path {
                        Image(systemName: "chevron.compact.right")
                            .foregroundStyle(.tertiary)
                            .accessibilityHidden(true)
                    }
                    Button {
                        Task { await model.open(crumb.path) }
                    } label: {
                        if let name = crumb.name {
                            Text(verbatim: name)
                        } else {
                            Label(host.connection.name, systemImage: "house")
                        }
                    }
                    .buttonStyle(.plain)
                    .fontWeight(crumb.path == directory.path ? .semibold : .regular)
                    .lineLimit(1)
                    .accessibilityIdentifier("add-project-crumb-\(crumb.path)")
                }
            }
            Spacer()
            if model.isLoading { ProgressView().controlSize(.small) }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    /// Finder's ⌘↓ (open the selected folder) and ⌘↑ (enclosing folder); Return stays Add. Invisible: the chevrons
    /// and breadcrumbs are what's clicked.
    private var keyboardCommands: some View {
        ZStack {
            Button("Open Selected Folder") {
                guard let entry = selectedEntry, let folder = model.directory?.path else { return }
                Task { await model.open(entry: entry, in: folder) }
            }
            .keyboardShortcut(.downArrow, modifiers: .command)
            .disabled(selectedEntry == nil)
            Button("Enclosing Folder") {
                guard let parent = model.directory?.parent else { return }
                Task { await model.open(parent) }
            }
            .keyboardShortcut(.upArrow, modifiers: .command)
            .disabled(model.directory?.parent == nil)
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }

    /// The selected entry when it can be opened.
    private var selectedEntry: HostEntry? {
        guard let selection = model.selection,
              let entry = model.directory?.entries.first(where: { $0.name == selection }), !entry.unreadable
        else { return nil }
        return entry
    }

    // MARK: Folders

    @ViewBuilder private var folders: some View {
        if let error = model.error {
            ContentUnavailableView {
                Label("Can't Open This Folder", systemImage: "exclamationmark.triangle")
            } description: {
                Text(UserMessage.folderText(for: error, hostName: host.connection.name))
            } actions: {
                HStack {
                    Button("Try Again") { Task { await model.retry() } }
                        .accessibilityIdentifier("add-project-retry")
                    // The privacy pane can only be opened on the Mac showing the sheet.
                    if host.ref == .local, (error as? ProtocolError)?.code == .permissionDenied {
                        Button("Open Privacy Settings") { NSWorkspace.shared.open(Self.privacySettingsURL) }
                            .accessibilityIdentifier("add-project-privacy-settings")
                    }
                }
            }
            .accessibilityIdentifier("add-project-error")
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let directory = model.directory {
            List(selection: $model.selection) {
                ForEach(directory.entries, id: \.name) { entry in
                    HStack(spacing: 4) {
                        HostFolderRow(entry: entry)
                            .accessibilityIdentifier("add-project-row-\(entry.name)")
                        // Unreadable: not navigable, so no chevron (kept as space so badges line up).
                        Button("Open \(entry.name)", systemImage: "chevron.right") {
                            Task { await model.open(entry: entry, in: directory.path) }
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                        .opacity(entry.unreadable ? 0 : 1)
                        .disabled(entry.unreadable)
                        .accessibilityHidden(entry.unreadable)
                        .accessibilityIdentifier("add-project-open-\(entry.name)")
                    }
                    .tag(entry.name)
                    .contentShape(Rectangle())
                    .simultaneousGesture(TapGesture(count: 2).onEnded {
                        Task { await model.open(entry: entry, in: directory.path) }
                    })
                }
            }
            .overlay {
                if directory.entries.isEmpty { ContentUnavailableView("No Folders", systemImage: "folder") }
            }
            .accessibilityIdentifier("add-project-list")
        } else {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 8) {
            // Projects are repo roots: say why Add names the repo rather than the folder picked or shown.
            if let repository = model.containingRepository {
                Text("Inside the repository “\(repository)”.")
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .accessibilityIdentifier("add-project-repo-note")
                    .transition(.opacity)
            }
            if case .existing(let id, let name) = model.target {
                Group {
                    Text("“\(name)” is already a project.")
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("add-project-existing-note")
                    Button("Show It") { show(id) }
                        .buttonStyle(.link)
                        .accessibilityIdentifier("add-project-show-existing")
                }
                .transition(.opacity)
            }
            if let addError {
                Text(addError)
                    .foregroundStyle(.statusError)
                    .lineLimit(2)
                    .accessibilityIdentifier("add-project-add-error")
                    .transition(.opacity)
            }
            Spacer()
            if isAdding {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityIdentifier("add-project-adding")
            }
            // Not while adding: closing then would leave the answer to change the sidebar selection anyway.
            Button("Cancel") { dismiss() }
                .keyboardShortcut(.cancelAction)
                .disabled(isAdding)
                .accessibilityIdentifier("add-project-cancel")
            Button(addTitle) { add() }
                .keyboardShortcut(.defaultAction)
                .disabled(!canAdd)
                .accessibilityIdentifier("add-project-add")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: model.target)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: model.containingRepository)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: addError)
    }

    private var addTitle: String {
        if case .add(_, let name) = model.target { String(localized: "Add “\(name)”") } else { String(localized: "Add") }
    }

    private var canAdd: Bool {
        model.canAdd && !isAdding
    }

    private func add() {
        guard canAdd, case .add(let path, _) = model.target else { return }
        isAdding = true
        addError = nil
        Task {
            defer { isAdding = false }
            do {
                let project = try await host.store.addProject(path: path)
                onChoose(project)
                dismiss()
            } catch {
                addError = UserMessage.text(for: error)
            }
        }
    }

    private func show(_ id: ProjectID) {
        guard let project = host.store.projects.first(where: { $0.id == id }) else { return }
        onChoose(project)
        dismiss()
    }
}
