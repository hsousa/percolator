import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

private struct Refusal: Error {}

/// A fake host: `/h/Code` holds `arbor` (already a project), `dotfiles` (a repo) and an unreadable `locked`; `/h/Code/dotfiles`
/// holds `zsh`.
@MainActor private final class AddFakes {
    nonisolated static let host = HostID(rawValue: "mac")
    nonisolated static let arbor = ProjectID(host: host, local: "arbor")
    var added: [String] = []
    var failure: (any Error)?
    /// Set while an add is parked, so a test can interleave a second Return.
    var parked: CheckedContinuation<Void, Never>?
    var park = false
    var shown: [Project] = []

    nonisolated static func directory(_ path: String?) -> HostDirectory {
        switch path ?? "/h/Code" {
        case "/h/Code/dotfiles":
            return HostDirectory(
                path: "/h/Code/dotfiles", home: "/h", parent: "/h/Code", repository: HostRepository(path: "/h/Code/dotfiles"),
                entries: [HostEntry(name: "zsh")], places: ["/h"], projectFolders: [])
        default:
            return HostDirectory(
                path: "/h/Code", home: "/h", parent: "/h",
                entries: [HostEntry(name: "arbor", isRepo: true, projectID: arbor), HostEntry(name: "dotfiles", isRepo: true), HostEntry(name: "locked", unreadable: true)],
                places: ["/h"], projectFolders: [ProjectFolder(path: "/h/Code", count: 1)])
        }
    }

    func project(_ path: String) -> Project {
        Project(id: ProjectID(host: Self.host, local: path), name: (path as NSString).lastPathComponent, path: path, isGitRepository: true)
    }

    func draft() -> AddProjectDraft {
        let draft = AddProjectDraft(
            hostName: "This Mac", isLocal: true,
            browse: { path in Self.directory(path) },
            add: { [self] path in
                if park { await withCheckedContinuation { parked = $0 } }
                if let failure { throw failure }
                added.append(path)
                return project(path)
            },
            existing: { [self] id in id == Self.arbor ? project("/h/Code/arbor") : nil })
        draft.onAdded = { [self] project in shown.append(project) }
        return draft
    }
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct AddProjectDraftTests {
    @Test func returnAddsTheShownFolderAndReportsTheProject() async {
        let fakes = AddFakes()
        let draft = fakes.draft()
        await draft.start()
        draft.browser.selection = "dotfiles"
        #expect(draft.addTitle == "Add “dotfiles”")
        #expect(await draft.commit())
        #expect(fakes.added == ["/h/Code/dotfiles"])
        #expect(fakes.shown.map(\.path) == ["/h/Code/dotfiles"])
        #expect(!draft.isAdding)
    }

    @Test func returnOnAnExistingProjectShowsItWithoutAdding() async {
        let fakes = AddFakes()
        let draft = fakes.draft()
        await draft.start()
        #expect(draft.browser.selection == "arbor", "the first folder is focused as it loads")
        #expect(await draft.commit())
        #expect(fakes.added.isEmpty)
        #expect(fakes.shown.map(\.path) == ["/h/Code/arbor"])
    }

    @Test func showingAProjectTheStoreNoLongerListsDoesNothing() async {
        let fakes = AddFakes()
        let draft = fakes.draft()
        await draft.start()
        draft.show(ProjectID(host: AddFakes.host, local: "gone"))
        #expect(fakes.shown.isEmpty)
    }

    @Test func nothingAddableCommitsNothing() async {
        let fakes = AddFakes()
        let draft = fakes.draft()
        await draft.start()
        draft.browser.selection = "locked"
        #expect(!draft.canAdd)
        #expect(await !draft.commit())
        #expect(fakes.added.isEmpty && fakes.shown.isEmpty)
    }

    @Test func aRefusalShowsInlineAndGoesAwayWhenTheTargetChanges() async {
        let fakes = AddFakes()
        fakes.failure = Refusal()
        let draft = fakes.draft()
        await draft.start()
        draft.browser.selection = "dotfiles"
        #expect(await !draft.commit())
        #expect(draft.error != nil)
        #expect(fakes.shown.isEmpty)
        draft.browser.selection = "arbor"
        #expect(draft.error == nil)
        #expect(!draft.isAdding)
    }

    @Test func aSecondReturnWhileAddingIsIgnored() async {
        let fakes = AddFakes()
        fakes.park = true
        let draft = fakes.draft()
        await draft.start()
        draft.browser.selection = "dotfiles"
        let first = Task { await draft.commit() }
        while fakes.parked == nil { await Task.yield() }
        #expect(draft.isAdding)
        #expect(!draft.canAdd)
        #expect(await !draft.commit())
        fakes.parked?.resume()
        #expect(await first.value)
        #expect(fakes.added == ["/h/Code/dotfiles"])
    }

    @Test func navigationKeysDriveTheBrowser() async {
        let fakes = AddFakes()
        let draft = fakes.draft()
        await draft.start()
        draft.moveSelection(by: 1)
        #expect(draft.browser.selection == "dotfiles")
        await draft.openSelected()
        #expect(draft.browser.directory?.path == "/h/Code/dotfiles")
        await draft.goBack()
        #expect(draft.browser.directory?.path == "/h/Code")
        await draft.goForward()
        #expect(draft.browser.directory?.path == "/h/Code/dotfiles")
        await draft.openEnclosing()
        #expect(draft.browser.directory?.path == "/h/Code")
    }

    @Test func openSelectedIgnoresAnUnreadableOrAbsentSelection() async {
        let fakes = AddFakes()
        let draft = fakes.draft()
        await draft.start()
        draft.browser.selection = nil
        await draft.openSelected()
        #expect(draft.browser.directory?.path == "/h/Code")
        draft.browser.selection = "locked"
        await draft.openSelected()
        #expect(draft.browser.directory?.path == "/h/Code")
    }

    @Test func startLoadsOnce() async {
        let fakes = AddFakes()
        let draft = fakes.draft()
        await draft.start()
        await draft.browser.open("/h/Code/dotfiles")
        await draft.start()  // the view reappearing must not reset the folder
        #expect(draft.browser.directory?.path == "/h/Code/dotfiles")
    }

    @Test func thePageIsTheAddProjectStep() {
        let page = AddProjectPage.make(AddFakes().draft())
        #expect(page.title == "Add Project")
        guard case .addProject = page.content else {
            Issue.record("not the add-project content")
            return
        }
    }
}
