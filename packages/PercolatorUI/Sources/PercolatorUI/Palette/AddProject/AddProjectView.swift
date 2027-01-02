import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// The palette's Add Project step (#916): the host's folders (`HostBrowserPane`) over a footer with what to warn about
/// (#544), the space the project lands in (#1725) and what ↵ adds. Draws `AddProjectDraft`; keys (↑↓ select, ⌘↑ ⌘↓ folders, ⌘[ ⌘] history, ↵ add) are
/// the palette's (`PaletteModel.handle`), clicks work too.
public struct AddProjectView: View {
    let draft: AddProjectDraft
    /// Opens the host's privacy pane (This Mac only: nil elsewhere), offered when a folder can't be read.
    let openPrivacySettings: (@MainActor () -> Void)?
    /// Pushes the location picker over the step (`LocationPickerPage`), which Back returns to as it was.
    let pushPage: @MainActor (PalettePage) -> Void
    @Environment(\.paletteGeometry) private var geometry
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(draft: AddProjectDraft, openPrivacySettings: (@MainActor () -> Void)? = nil, pushPage: @escaping @MainActor (PalettePage) -> Void) {
        self.pushPage = pushPage
        self.draft = draft
        self.openPrivacySettings = openPrivacySettings
    }

    private var browser: HostBrowserModel { draft.browser }

    public var body: some View {
        VStack(spacing: 0) {
            // The Mac's are in the palette's header.
            if geometry.choiceStyle == .segmented, draft.tabs.count > 1 {
                AddProjectTabs(draft: draft)
                    .padding(.horizontal, Spacing.l)
                    .padding(.vertical, Spacing.s)
            }
            if draft.tab == .clone, let clone = draft.clone {
                CloneView(draft: clone, chooseSpace: { space in Task { await draft.choose(space: space) } }, chooseLocation: {
                    pushPage(LocationPickerPage.make($0))
                })
            } else if draft.tab == .new, let create = draft.create {
                NewProjectView(draft: create, chooseSpace: { space in Task { await draft.choose(space: space) } }, chooseLocation: {
                    pushPage(LocationPickerPage.make($0))
                })
            } else {
                folder
            }
        }
    }

    private var folder: some View {
        VStack(spacing: 0) {
            HostBrowserPane(
                browser: browser, hostName: draft.hostName, idPrefix: "palette-add-project", openPrivacySettings: openPrivacySettings,
                suggestions: draft.suggestions, isAdding: draft.isAdding)
            Divider()
            footer
        }
        .task { await draft.start() }
    }

    // MARK: Footer

    private var footer: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            FolderRiskNote(risk: draft.risk, accessibilityID: "palette-add-project-risk")
            if !draft.showsSuggestions, let offer = draft.offer, draft.offersRepositories, let folder = browser.plainFolder {
                RepositoryOfferView(offer: offer, folder: (folder as NSString).lastPathComponent, isAdding: draft.isAdding) {
                    Task { await draft.addFolder() }
                }
            }
            actions
        }
        .padding(.horizontal, Spacing.l)
        .padding(.vertical, Spacing.s)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: browser.target)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: browser.containingRepository)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: draft.error)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: draft.risk)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: draft.offer?.names)
    }

    private var actions: some View {
        HStack(spacing: Spacing.m) {
            SpaceMenu(
                spaces: draft.placement.choices, selection: draft.placement.space, accessibilityID: "palette-add-project-space"
            ) { space in Task { await draft.choose(space: space) } }
                .disabled(draft.isAdding)
            // Projects are repo roots: say why Add names the repo rather than the folder picked or shown.
            if !draft.showsSuggestions, let repository = browser.containingRepository {
                Text(paletteText("Inside the repository “\(repository)”."))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .accessibilityIdentifier("palette-add-project-repo-note")
                    .transition(.opacity)
            }
            if !draft.showsSuggestions, case .existing(let id, let name) = browser.target {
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
    }
}
