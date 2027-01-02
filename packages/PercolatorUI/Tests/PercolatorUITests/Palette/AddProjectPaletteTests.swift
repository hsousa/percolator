import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// Add Project as a palette step (#916): the model routes the keys to the draft.
@MainActor @Suite(.timeLimit(.minutes(1))) struct AddProjectPaletteTests {
    private nonisolated static let host = HostID(rawValue: "mac")

    private func draft(clone: CloneDraft? = nil, added: @escaping @MainActor (String) -> Void = { _ in }) -> AddProjectDraft {
        let draft = AddProjectDraft(
            hostName: "This Mac", isLocal: true,
            placement: ProjectPlacement(spaces: { [] }, suggested: { nil }, defaultFolder: { _ in throw CancellationError() }),
            browse: { path, _ in
                if path == "/h" {
                    return HostDirectory(path: "/h", home: "/h", parent: "/", entries: [HostEntry(name: "Code")], places: ["/h"], projectFolders: [])
                }
                if path == "/h/Code/dotfiles" {
                    return HostDirectory(
                        path: "/h/Code/dotfiles", home: "/h", parent: "/h/Code", repository: HostRepository(path: "/h/Code/dotfiles"),
                        entries: [], places: ["/h"], projectFolders: [])
                }
                return HostDirectory(
                    path: "/h/Code", home: "/h", parent: "/h",
                    entries: [HostEntry(name: "arbor"), HostEntry(name: "dotfiles", isRepo: true)], places: ["/h"], projectFolders: [])
            },
            add: { path, _ in
                added(path)
                return Project(id: ProjectID(host: Self.host, local: path), name: "p", path: path, isGitRepository: true)
            },
            existing: { _ in nil }, clone: clone)
        return draft
    }

    private func clone(address: String = "", started: @escaping @MainActor (String) -> Void = { _ in }) -> CloneDraft {
        CloneDraft(
            address: address, hostName: "This Mac", isLocal: true,
            placement: ProjectPlacement(spaces: { [] }, suggested: { nil }, defaultFolder: { _ in
                HostDirectory(path: "/h/Code", home: "/h", parent: "/h", entries: [], places: [], projectFolders: [])
            }),
            source: CloneDraft.Source(
                clones: { [] },
                start: { url, parent, _ in
                    started(url)
                    return ProjectClone(id: "1", url: url, path: parent)
                },
                cancel: { _ in }, follow: { _, _ in }, project: { _ in nil }, browse: { _ in throw CancellationError() },
                check: { parent, _, _ in HostDestination(path: parent, parent: parent, home: "/h", state: .newFolder) }))
    }

    private func model(_ draft: AddProjectDraft) -> PaletteModel {
        PaletteModel(
            plugins: [], context: PaletteContext(windowHost: .local, hosts: [PaletteHost(ref: .local, name: "This Mac")]),
            page: AddProjectPage.make(draft))
    }

    @Test func theStepExposesItsDraftAndTheBreadcrumb() {
        let draft = draft()
        let model = model(draft)
        #expect(model.addProject === draft)
        #expect(model.breadcrumb == ["Add Project"])
        #expect(model.form == nil && model.newSession == nil)
    }

    @Test func arrowKeysMoveTheSelectionAndAreHandled() async {
        let draft = draft()
        let model = model(draft)
        await draft.start()
        #expect(draft.browser.selection == "arbor", "a row is focused as soon as the folder loads")
        #expect(model.handle(.down))
        #expect(draft.browser.selection == "dotfiles")
        #expect(model.handle(.up))
        #expect(draft.browser.selection == "arbor")
    }

    @Test func commandArrowsAndBracketsNavigate() async {
        let draft = draft()
        let model = model(draft)
        await draft.start()
        model.handle(.down)
        #expect(model.handle(.commandDown))
        #expect(await waitFor { draft.browser.directory?.path == "/h/Code/dotfiles" })
        #expect(model.handle(.historyBack))
        #expect(await waitFor { draft.browser.directory?.path == "/h/Code" })
        #expect(model.handle(.historyForward))
        #expect(await waitFor { draft.browser.directory?.path == "/h/Code/dotfiles" })
        #expect(model.handle(.commandUp))
        #expect(await waitFor { draft.browser.directory?.path == "/h/Code" })
        #expect(model.handle(.commandUp))
        #expect(await waitFor { draft.browser.directory?.path == "/h" })
    }

    @Test func returnAddsAndTheHookCanCloseThePalette() async {
        var addedPaths: [String] = []
        let draft = draft { addedPaths.append($0) }
        let model = model(draft)
        var closed = false
        model.onClose = { closed = true }
        draft.onAdded = { _ in model.close() }
        await draft.start()
        #expect(model.handle(.enter))
        #expect(await waitFor { addedPaths == ["/h/Code/arbor"] })
        #expect(await waitFor { closed })
    }

    @Test func backspaceOnTheEmptyFieldKeepsTheStepOpen() async {
        let model = model(draft())
        #expect(!model.handle(.backspaceOnEmpty))
        #expect(model.addProject != nil)
    }

    @Test func escapeClosesAPaletteOpenedOnTheStep() {
        let model = model(draft())
        var closed = false
        model.onClose = { closed = true }
        model.handle(.escape)
        #expect(closed)
    }

    @Test func theBrowserKeysDoNothingOnOtherPages() {
        let model = PaletteModel(
            plugins: [], context: PaletteContext(windowHost: .local, hosts: [PaletteHost(ref: .local, name: "This Mac")]))
        #expect(!model.handle(.commandUp) && !model.handle(.commandDown))
        #expect(!model.handle(.historyBack) && !model.handle(.historyForward))
    }

    /// On Clone the folder browser isn't shown: its keys stay the field's, and ↵ clones (#1726).
    @Test func onTheCloneTabTheKeysAreTheForms() async {
        var started: [String] = []
        let clone = clone(address: "acme/widgets") { started.append($0) }
        let draft = draft(clone: clone) { _ in Issue.record("added") }
        let model = model(draft)
        #expect(draft.tab == .clone, "opened for an address")
        #expect(draft.primaryTitle == "Clone")
        #expect(!model.handle(.down) && !model.handle(.commandUp) && !model.handle(.historyBack) && !model.handle(.backspaceOnEmpty))
        await clone.start()
        #expect(await waitFor { clone.canClone })
        #expect(model.handle(.enter))
        #expect(await waitFor { started == ["https://github.com/acme/widgets"] })
        draft.tab = .folder
        #expect(draft.primaryTitle == "Add")
        await draft.start()
        #expect(model.handle(.down))
        #expect(draft.browser.selection == "dotfiles")
    }

    @Test func withoutAnAddressItOpensOnTheFolder() {
        #expect(draft(clone: clone()).tab == .folder)
        #expect(draft().clone == nil)
    }
}
