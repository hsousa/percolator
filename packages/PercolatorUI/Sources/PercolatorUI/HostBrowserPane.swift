import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// The host's folders as Add Project (#916) and the location picker (#1725) show them: places beside the folders of the
/// shown directory (repo and config badges, folders that already are projects greyed) under a breadcrumb bar.
/// Draws `HostBrowserModel`; ids are `<idPrefix>-list`, `-row-<name>`, `-open-<name>`, `-crumb-<path>`…
struct HostBrowserPane: View {
    let browser: HostBrowserModel
    let hostName: String
    let idPrefix: String
    /// Opens the host's privacy pane (This Mac only: nil elsewhere), offered when a folder can't be read.
    let openPrivacySettings: (@MainActor () -> Void)?
    /// The repositories used with an agent, a place of their own when there are any (#1728): Add Project only.
    let suggestions: SuggestedRepositories?
    /// Picking among them waits while an add runs.
    let isAdding: Bool
    /// The places row picked last, so a folder that is a place and a project folder keeps the row that was clicked.
    @State private var pickedPlace: PlaceTag?

    init(
        browser: HostBrowserModel, hostName: String, idPrefix: String, openPrivacySettings: (@MainActor () -> Void)?,
        suggestions: SuggestedRepositories? = nil, isAdding: Bool = false
    ) {
        self.suggestions = suggestions
        self.isAdding = isAdding
        self.browser = browser
        self.hostName = hostName
        self.idPrefix = idPrefix
        self.openPrivacySettings = openPrivacySettings
    }

    var body: some View {
        HStack(spacing: 0) {
            places.frame(width: 170)
            Divider()
            if let suggestions, suggestions.isShown {
                SuggestedRepositoriesView(suggestions: suggestions, hostName: hostName, idPrefix: idPrefix).disabled(isAdding)
            } else {
                VStack(spacing: 0) {
                    navigationBar
                    Divider()
                    folders
                }
            }
        }
    }

    // MARK: Places

    private var places: some View {
        List(selection: placeSelection) {
            if let suggestions, suggestions.isOffered {
                Section(paletteText("Suggestions")) {
                    placeRow(
                        SuggestedRepositoriesText.place, systemImage: "clock", tag: .suggestions, count: suggestions.repositories.count,
                        countLabel: SuggestedRepositoriesText.count(suggestions.repositories.count))
                }
            }
            if let directory = browser.directory {
                Section(hostName) {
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
        case suggestions

        var path: String? {
            switch self {
            case .suggestions: nil
            case .place(let path), .projectFolder(let path): path
            }
        }

        var idSuffix: String {
            switch self {
            case .place(let path): "place-\(path)"
            case .projectFolder(let path): "folder-\(path)"
            case .suggestions: "used"
            }
        }
    }

    private var placeSelection: Binding<PlaceTag?> {
        Binding(
            get: {
                if suggestions?.isShown == true { return .suggestions }
                guard let directory = browser.directory else { return nil }
                if let pickedPlace, pickedPlace.path == directory.path { return pickedPlace }
                if directory.places.contains(directory.path) { return .place(directory.path) }
                if directory.projectFolders.contains(where: { $0.path == directory.path }) { return .projectFolder(directory.path) }
                return nil
            },
            set: { tag in
                guard let tag else { return }
                suggestions?.isShown = tag == .suggestions
                guard let path = tag.path else { return }
                pickedPlace = tag
                Task { await browser.open(path) }
            })
    }

    private func placeRow(_ title: String, systemImage: String, tag: PlaceTag, count: Int? = nil, countLabel: String? = nil) -> some View {
        HStack {
            // A phone's column cuts "Used with agents" to nothing readable on one line.
            Label(title, systemImage: systemImage).lineLimit(tag == .suggestions ? 2 : 1).truncationMode(.middle)
            Spacer()
            if let count { Text(count, format: .number).foregroundStyle(.secondary) }
        }
        // One element with a spelled-out label: `.combine` left a List row's label empty on macOS.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            countLabel.map { "\(title), \($0)" }
                ?? count.map { $0 == 1 ? paletteText("\(title), 1 project") : paletteText("\(title), \($0) projects") } ?? title)
        .accessibilityIdentifier("\(idPrefix)-\(tag.idSuffix)")
        .tag(tag)
    }

    // MARK: Navigation

    private var navigationBar: some View {
        HStack(spacing: Spacing.s) {
            ControlGroup {
                Button(paletteText("Back"), systemImage: "chevron.left") { Task { await browser.goBack() } }
                    .disabled(!browser.canGoBack)
                    .accessibilityIdentifier("\(idPrefix)-back")
                Button(paletteText("Forward"), systemImage: "chevron.right") { Task { await browser.goForward() } }
                    .disabled(!browser.canGoForward)
                    .accessibilityIdentifier("\(idPrefix)-forward")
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
                            Label(hostName, systemImage: "house")
                        }
                    }
                    .buttonStyle(.plain)
                    .fontWeight(crumb.path == directory.path ? .semibold : .regular)
                    .lineLimit(1)
                    .accessibilityIdentifier("\(idPrefix)-crumb-\(crumb.path)")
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
                Text(ErrorMessage.folderText(for: error, hostName: hostName))
            } actions: {
                HStack {
                    Button(paletteText("Try Again")) { Task { await browser.retry() } }
                        .accessibilityIdentifier("\(idPrefix)-retry")
                    if let openPrivacySettings, (error as? ProtocolError)?.code == .permissionDenied {
                        Button(paletteText("Open Privacy Settings")) { openPrivacySettings() }
                            .accessibilityIdentifier("\(idPrefix)-privacy-settings")
                    }
                }
            }
            .emptyStateFill()
            .accessibilityIdentifier("\(idPrefix)-error")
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
                    .accessibilityIdentifier("\(idPrefix)-list")
                }
                .onChange(of: browser.selection) { _, name in
                    if let name { proxy.scrollTo(name) }
                }
                // A warning in the footer (#544) takes its height from the list: the row it is about stays in view.
                .onGeometryChange(for: CGFloat.self, of: \.size.height) { old, new in
                    if new < old, let name = browser.selection { proxy.scrollTo(name) }
                }
            }
            .overlay {
                if directory.entries.isEmpty { ContentUnavailableView(paletteText("No Folders"), systemImage: "folder").emptyStateFill() }
            }
        } else {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func folderRow(_ entry: HostEntry, in directory: HostDirectory) -> some View {
        HStack(spacing: 4) {
            HostFolderRow(entry: entry)
                .accessibilityIdentifier("\(idPrefix)-row-\(entry.name)")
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
            .accessibilityIdentifier("\(idPrefix)-open-\(entry.name)")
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
}
