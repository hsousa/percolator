#if os(macOS)
import AppKit
#endif
import Foundation
import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

/// A host that creates projects: what it was asked, and its answer as the test sets it.
@MainActor private final class CreateHost {
    nonisolated static let host = HostID(rawValue: "mac")
    nonisolated static let main = SpaceID(host: host, local: "main")
    nonisolated static let work = SpaceID(host: host, local: "work")
    nonisolated static let project = Project(id: ProjectID(host: host, local: "m"), name: "moon", path: "/h/Code/moon", isGitRepository: true)

    struct Creation: Equatable {
        var name: String
        var parent: String
        var git: Bool
        var space: SpaceID?
    }

    var creations: [Creation] = []
    var checks: [String] = []
    var failure: (any Error)?
    var state = HostDestination.State.newFolder
    /// Runs while the host creates.
    var during: () async -> Void = {}
    let clock = ManualClock()

    func draft() -> NewProjectDraft {
        NewProjectDraft(
            hostName: "Studio", isLocal: false,
            placement: ProjectPlacement(
                spaces: { [SidebarSpace(id: Self.main, name: "Main"), SidebarSpace(id: Self.work, name: "Work")] }, suggested: { Self.main },
                defaultFolder: { space in
                    HostDirectory(path: space == Self.work ? "/h/Work" : "/h/Code", home: "/h", parent: "/h", entries: [], places: [], projectFolders: [])
                }),
            source: NewProjectDraft.Source(
                create: { name, parent, git, space in
                    self.creations.append(Creation(name: name, parent: parent, git: git, space: space))
                    await self.during()
                    if let failure = self.failure { throw failure }
                    return Self.project
                },
                browse: { _ in throw CancellationError() },
                check: { parent, name, _ in await self.check(parent + "/" + (name ?? ""), parent: parent) }),
            clock: clock)
    }

    private func check(_ path: String, parent: String) -> HostDestination {
        checks.append(path)
        return HostDestination(path: path, parent: parent, home: "/h", state: state)
    }

    func ready(_ name: String = "moon") async -> NewProjectDraft {
        let draft = draft()
        await draft.start()
        draft.name = name
        await answer(draft)
        return draft
    }

    func answer(_ draft: NewProjectDraft) async {
        await clock.waitForSleepers()
        clock.advance(by: .milliseconds(200))
        #expect(await waitFor { draft.destination.answer != nil })
    }
}

/// Add Project's New tab (#368).
@MainActor @Suite(.timeLimit(.minutes(1))) struct NewProjectDraftTests {
    private nonisolated static let noIdentity = ProtocolError(code: .gitIdentityMissing, message: "m")

    @Test func returnCreatesWhatTheFormSays() async {
        let host = CreateHost()
        var created: [SpaceID?] = []
        let draft = await host.ready(" Moon Garden ")
        draft.onCreated = { #expect($0 == CreateHost.project); created.append($1) }
        #expect(host.checks == ["/h/Code/Moon Garden"])
        // The answer belongs to the space that was confirmed.
        host.during = {
            #expect(draft.isCreating && !draft.canCreate)
            #expect(await !draft.commit(), "↵ twice creates once")
            await draft.placement.choose(space: CreateHost.work)
        }
        #expect(await draft.commit())
        #expect(host.creations == [.init(name: "Moon Garden", parent: "/h/Code", git: true, space: CreateHost.main)])
        #expect(created == [CreateHost.main])
        #expect(draft.name.isEmpty && !draft.isCreating)
    }

    @Test func nothingIsCreatedWithoutANameOrWhereItCantGo() async {
        let host = CreateHost()
        let empty = host.draft()
        await empty.start()
        empty.name = "  "
        #expect(await !empty.commit())
        #expect(host.checks.isEmpty)
        host.state = .notEmpty
        #expect(await !host.ready().commit())
        #expect(host.creations.isEmpty)
    }

    /// Set on the host or turned off here: either way the same form goes on.
    @Test func withoutAGitIdentityTheFormSaysSoAndStays() async {
        let host = CreateHost()
        var failures: [NewProjectText.Failure] = []
        let draft = await host.ready()
        draft.onFailed = { failures.append($0) }
        host.failure = Self.noIdentity
        #expect(await !draft.commit())
        #expect(draft.failure?.title == "Git doesn’t know who you are on Studio.")
        #expect(failures == [draft.failure].compactMap { $0 } && draft.name == "moon")
        await host.answer(draft)
        #expect(draft.canCreate, "it can be tried again")
        draft.usesGit = false
        #expect(draft.failure == nil)
        host.failure = nil
        #expect(await draft.commit())
        #expect(host.creations.map(\.git) == [true, false])
    }

    @Test(arguments: ["name", "location", "space"])
    func aRefusalStaysUntilTheFormChanges(change: String) async {
        let host = CreateHost()
        let draft = await host.ready()
        host.failure = ProtocolError(code: .invalidRequest, message: "/h/Code/moon is already a project")
        #expect(await !draft.commit())
        #expect(draft.failure == NewProjectText.Failure(title: nil, explanation: "/h/Code/moon is already a project"))
        switch change {
        case "name": draft.name = "sun"
        case "location": draft.makePicker().onChosen?("/h/Else")
        default: await draft.placement.choose(space: CreateHost.work)
        }
        #expect(draft.failure == nil)
    }

    @Test func thePickersChoiceIsCheckedAgain() async {
        let host = CreateHost()
        let draft = await host.ready()
        let picker = draft.makePicker()
        #expect(picker.name == "moon")
        picker.onChosen?("/h/Else")
        await host.answer(draft)
        #expect(draft.placement.location == "/h/Else" && host.checks.last == "/h/Else/moon")
    }

    @Test func wording() {
        let local = NewProjectText.failure(Self.noIdentity, hostName: "Studio", isLocal: true)
        #expect(local.summary == "Git doesn’t know who you are on this Mac. Set user.name and user.email for the first commit, or turn off Git repository. Nothing was created.")
        let git = NewProjectText.failure(ProtocolError(code: .gitFailed, message: "git init failed"), hostName: "Studio", isLocal: true)
        #expect(git.summary == "Git failed. (git init failed)")
        #expect(NewProjectText.failure(CancellationError(), hostName: "Studio", isLocal: true).title == nil)
        #expect(NewProjectText.gitNote(true) != NewProjectText.gitNote(false))
    }
}

#if os(macOS)
/// The form laid out as the Mac and iOS draw it. Its clicks: `NewProjectUITests` (Mac), `PaletteFormsUITests` (iOS).
@MainActor @Suite(.timeLimit(.minutes(1))) struct NewProjectViewHostedTests {
    @Test(arguments: [PaletteGeometry.mac, .touch])
    func laysOutWithAndWithoutAFailure(geometry: PaletteGeometry) async {
        let host = CreateHost()
        let draft = await host.ready()
        func height() -> CGFloat {
            let view = NewProjectView(draft: draft, chooseSpace: { _ in }, chooseLocation: { _ in })
                .environment(\.paletteGeometry, geometry).frame(width: 400)
            let hosting = NSHostingView(rootView: view)
            let window = TestWindow(width: 400, height: 500)
            window.contentView = hosting
            hosting.layoutSubtreeIfNeeded()
            defer { window.contentView = nil }
            return hosting.fittingSize.height
        }
        let plain = height()
        #expect(plain > 0)
        host.failure = ProtocolError(code: .gitIdentityMissing, message: "m")
        #expect(await !draft.commit())
        #expect(height() > plain, "the failure isn't shown")
    }
}
#endif
