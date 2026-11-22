import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// The palette's Add Project step (#916): places beside the folders of the shown directory (repo and config badges,
/// folders that already are projects greyed), a breadcrumb bar and a footer saying what ↵ adds. Draws `AddProjectDraft`;
/// keys (↑↓ select, ⌘↑ ⌘↓ folders, ⌘[ ⌘] history, ↵ add) are the palette's (`PaletteModel.handle`), clicks work too.
public struct AddProjectView: View {
    let draft: AddProjectDraft
    /// Opens the host's privacy pane (This Mac only: nil elsewhere), offered when a folder can't be read.
    let openPrivacySettings: (@MainActor () -> Void)?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The places row picked last, so a folder that is a place and a project folder keeps the row that was clicked.
    @State private var pickedPlace: PlaceTag?

    public init(draft: AddProjectDraft, openPrivacySettings: (@MainActor () -> Void)? = nil) {
        self.draft = draft
        self.openPrivacySettings = openPrivacySettings
    }

    private var browser: HostBrowserModel { draft.browser }

    public var body: some View {
        HStack(spacing: 0) {
            places.frame(width: 170)
            Divider()
            VStack(spacing: 0) {
                navigationBar
                Divider()
                folders
                Divider()
                footer
            }
        }
        .task { await draft.start() }
    }

    // MARK: Places

    private var places: some View {
        List(selection: placeSelection) {
            if let directory = browser.directory {
                Section(draft.hostName) {
                    ForEach(directory.places, id: \.self) { place in
                        let isHome = place == directory.home
                        placeRow(
                            isHome ? paletteText("Home") : (place as NSString).lastPathComponent,
                            systemImage: isHome ? "house" : "folder", tag: .place(place))
                    }
                }
                if !directory.projectFolders.isEmpty {
                    Section(paletteText("Project Folders")) {
                        ForEach(directory.projectFolders, id: \.path) { folder in
                            placeRow(
                                HostBrowserModel.displayPath(folder.path, home: directory.home), systemImage: "folder",
                                tag: .projectFolder(folder.path), count: folder.count)
                        }
                    }
                }
            }
        }
        .listStyle(.sidebar)
    }

    /// A folder can be both a place and a project folder (~/Developer): its rows get distinct tags and ids.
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
            case .place(let path): "palette-add-project-place-\(path)"
            case .projectFolder(let path): "palette-add-project-folder-\(path)"
            }
        }
    }

    private var placeSelection: Binding<PlaceTag?> {
        Binding(
            get: {
                guard let directory = browser.directory else { return nil }
                if let pickedPlace, pickedPlace.path == directory.path { return pickedPlace }
                if directory.places.contains(directory.path) { return .place(directory.path) }
                if directory.projectFolders.contains(where: { $0.path == directory.path }) { return .projectFolder(directory.path) }
                return nil
            },
            set: { tag in
                guard let tag else { return }
                pickedPlace = tag
                Task { await browser.open(tag.path) }
            })
    }

    private func placeRow(_ title: String, systemImage: String, tag: PlaceTag, count: Int? = nil) -> some View {
        HStack {
            Label(title, systemImage: systemImage).lineLimit(1).truncationMode(.middle)
            Spacer()
            if let count { Text(count, format: .number).foregroundStyle(.secondary) }
        }
        // One element with a spelled-out label: `.combine` left a List row's label empty on macOS.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(count.map { $0 == 1 ? paletteText("\(title), 1 project") : paletteText("\(title), \($0) projects") } ?? title)
        .accessibilityIdentifier(tag.accessibilityID)
        .tag(tag)
    }

    // MARK: Navigation

    private var navigationBar: some View {
        HStack(spacing: Spacing.s) {
            ControlGroup {
                Button(paletteText("Back"), systemImage: "chevron.left") { Task { await draft.goBack() } }
                    .disabled(!browser.canGoBack)
                    .accessibilityIdentifier("palette-add-project-back")
                Button(paletteText("Forward"), systemImage: "chevron.right") { Task { await draft.goForward() } }
                    .disabled(!browser.canGoForward)
                    .accessibilityIdentifier("palette-add-project-forward")
            }
            .labelStyle(.iconOnly)
            .fixedSize()
            if let directory = browser.directory {
                let crumbs = HostBrowserModel.crumbs(for: directory.path, home: directory.home)
                ForEach(crumbs, id: \.path) { crumb in
                    if crumb.path != crumbs.first?.path {
                        Image(systemName: "chevron.compact.right").foregroundStyle(.tertiary).accessibilityHidden(true)
                    }
                    Button {
                        Task { await browser.open(crumb.path) }
                    } label: {
                        if let name = crumb.name {
                            Text(verbatim: name)
                        } else {
                            Label(draft.hostName, systemImage: "house")
                        }
                    }
                    .buttonStyle(.plain)
                    .fontWeight(crumb.path == directory.path ? .semibold : .regular)
                    .lineLimit(1)
                    .accessibilityIdentifier("palette-add-project-crumb-\(crumb.path)")
                }
            }
            Spacer()
            if browser.isLoading { ProgressView().controlSize(.small) }
        }
        .padding(.horizontal, Spacing.m)
        .padding(.vertical, Spacing.s)
    }

    // MARK: Folders

    @ViewBuilder private var folders: some View {
        if let error = browser.error {
            ContentUnavailableView {
                Label(paletteText("Can't Open This Folder"), systemImage: "exclamationmark.triangle")
            } description: {
                Text(ErrorMessage.folderText(for: error, hostName: draft.hostName))
            } actions: {
                HStack {
                    Button(paletteText("Try Again")) { Task { await browser.retry() } }
                        .accessibilityIdentifier("palette-add-project-retry")
                    if let openPrivacySettings, (error as? ProtocolError)?.code == .permissionDenied {
                        Button(paletteText("Open Privacy Settings")) { openPrivacySettings() }
                            .accessibilityIdentifier("palette-add-project-privacy-settings")
                    }
                }
            }
            .accessibilityIdentifier("palette-add-project-error")
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let directory = browser.directory {
            // Own rows, not a `List(selection:)`: the palette's panel takes the keys, so a List never has focus and
            // would draw its selection grey (inactive). The highlight is `PaletteRowView`'s.
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(directory.entries, id: \.name) { entry in
                            folderRow(entry, in: directory)
                        }
                    }
                    .padding(Spacing.xs)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("palette-add-project-list")
                }
                .onChange(of: browser.selection) { _, name in
                    if let name { proxy.scrollTo(name) }
                }
            }
            .overlay {
                if directory.entries.isEmpty { ContentUnavailableView(paletteText("No Folders"), systemImage: "folder") }
            }
        } else {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func folderRow(_ entry: HostEntry, in directory: HostDirectory) -> some View {
        HStack(spacing: 4) {
            HostFolderRow(entry: entry)
                .accessibilityIdentifier("palette-add-project-row-\(entry.name)")
            // Unreadable: not navigable, so no chevron (kept as space so badges line up).
            Button(paletteText("Open \(entry.name)"), systemImage: "chevron.right") {
                Task { await browser.open(entry: entry, in: directory.path) }
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .opacity(entry.unreadable ? 0 : 1)
            .disabled(entry.unreadable)
            .accessibilityHidden(entry.unreadable)
            .accessibilityIdentifier("palette-add-project-open-\(entry.name)")
        }
        .padding(.horizontal, Spacing.m)
        .padding(.vertical, Spacing.xs)
        .background(
            browser.selection == entry.name ? Color.accentColor.opacity(0.2) : .clear, in: RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
        .id(entry.name)
        .onTapGesture { browser.selection = entry.name }
        .simultaneousGesture(TapGesture(count: 2).onEnded {
            Task { await browser.open(entry: entry, in: directory.path) }
        })
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: Spacing.m) {
            // Projects are repo roots: say why Add names the repo rather than the folder picked or shown.
            if let repository = browser.containingRepository {
                Text(paletteText("Inside the repository “\(repository)”."))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .accessibilityIdentifier("palette-add-project-repo-note")
                    .transition(.opacity)
            }
            if case .existing(let id, let name) = browser.target {
                Group {
                    Text(paletteText("“\(name)” is already a project."))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .accessibilityIdentifier("palette-add-project-existing-note")
                    Button(paletteText("Show It")) { draft.show(id) }
                        .linkButtonStyle()
                        .accessibilityIdentifier("palette-add-project-show-existing")
                }
                .transition(.opacity)
            }
            if let error = draft.error {
                Text(error)
                    .foregroundStyle(.statusError)
                    .lineLimit(2)
                    .accessibilityIdentifier("palette-add-project-add-error")
                    .transition(.opacity)
            }
            Spacer()
            if draft.isAdding {
                ProgressView().controlSize(.small).accessibilityIdentifier("palette-add-project-adding")
            }
            Button(draft.addTitle) { Task { await draft.commit() } }
                .disabled(!draft.canAdd)
                .accessibilityIdentifier("palette-add-project-add")
        }
        .padding(.horizontal, Spacing.l)
        .padding(.vertical, Spacing.s)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: browser.target)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: browser.containingRepository)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: draft.error)
    }
}
