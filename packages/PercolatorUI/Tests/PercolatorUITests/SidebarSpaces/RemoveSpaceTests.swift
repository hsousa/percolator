import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// #1580 (ADR 0060): Remove Space's question and what each answer sends, and Edit / New Space's requests.
@MainActor @Suite(.timeLimit(.minutes(1))) struct RemoveSpaceTests {
    typealias F = SpaceFixtures

    private func confirmation(_ space: SpaceID, layout: SidebarLayout = F.layout, sessions: [Session] = []) -> RemoveSpaceConfirmation? {
        RemoveSpaceConfirmation(space: space, layout: layout, projects: F.projects, sessions: sessions)
    }

    // MARK: The question

    @Test func itCountsTheSpacesProjectsGroupedOnesIncluded() throws {
        let sessions = [F.session("1", in: F.a), F.session("2", in: F.b, busy: true), F.session("3", in: F.c), F.session("4", in: F.c, status: .archived)]
        let work = try #require(confirmation(F.work, sessions: sessions))
        #expect(work.projects.map(\.projectID) == [F.b, F.c])
        #expect(work.title == "Remove “Work”?")
        #expect(work.summary == "It has 2 projects and 2 sessions.")
        #expect(work.removalDetail == "Stops 1 agent. Removes 2 sessions and archived history. Files and worktrees stay on disk.")
        let home = try #require(confirmation(F.home))
        #expect(home.summary == "It has 1 project.")
        #expect(home.removalDetail == "Removes archived history. Files and worktrees stay on disk.")
    }

    /// #1634: a workspace is no session to the person, but its work stops.
    @Test func itLeavesWorkspacesOutOfTheCountAndNamesTheirWork() throws {
        let workspace = F.session("ws", in: F.b, busy: true)
        var projects = F.projects
        let index = try #require(projects.firstIndex { $0.id == F.b })
        projects[index].workspaceSessionID = workspace.id
        let asked = try #require(RemoveSpaceConfirmation(space: F.work, layout: F.layout, projects: projects, sessions: [workspace]))
        #expect(asked.summary == "It has 2 projects.")
        #expect(asked.removalDetail == "Stops 1 agent. Removes archived history. Files and worktrees stay on disk.")
    }

    @Test func itNamesTheWorkThatWontLand() throws {
        func detail(_ count: Int) throws -> String {
            let queue = ProjectMergeQueue(projectID: F.b, entries: (0..<count).map { MergeQueueFixtures.entry("\($0)") })
            let asked = RemoveSpaceConfirmation(space: F.work, layout: F.layout, projects: F.projects, sessions: [], queues: [F.b: queue])
            return try #require(asked).removalDetail
        }
        #expect(try detail(1).hasPrefix("1 submission in the merge queue won't land."))
        #expect(try detail(2).hasPrefix("2 submissions in merge queues won't land."))
    }

    @Test func theNeighbourIsTheSpaceBeforeElseTheNext() throws {
        #expect(try #require(confirmation(F.home)).defaultDestination == F.work)
        #expect(try #require(confirmation(F.work)).defaultDestination == F.home)
        #expect(try #require(confirmation(F.play)).defaultDestination == F.work)
        #expect(try #require(confirmation(F.work)).destinations.map(\.id) == [F.home, F.play])
    }

    @Test func anEmptySpaceIsntAskedAboutAndTheLastOneStays() throws {
        #expect(try #require(confirmation(F.play)).asks == false)
        #expect(try #require(confirmation(F.home)).asks)
        // Only empty groups: nothing to ask.
        var layout = F.layout
        layout.entries.append(.group(SidebarGroup(id: GroupID(host: F.host, local: "e"), name: "E", space: F.play)))
        #expect(try #require(confirmation(F.play, layout: layout)).asks == false)
        #expect(confirmation(F.home, layout: SidebarLayout(entries: [.project(F.a)], spaces: [F.space(F.home, "Home")])) == nil)
        #expect(confirmation(SpaceID(host: F.host, local: "gone")) == nil)
    }

    // MARK: Moving

    @Test func movingIsOneOpAndRemovesNoProject() async throws {
        let (store, link) = await F.connected()
        #expect(await RemoveSpaceFlow.remove(try #require(confirmation(F.work)), choice: .move(into: F.play), store: store) == .removed)
        #expect(link.ops == [[.deleteSpace(F.work, into: F.play)]])
        #expect(link.removals.isEmpty)
        await store.stop()
    }

    @Test func aRefusedMoveIsAlertTextAndAGoneSpaceSendsNothing() async throws {
        let (store, link) = await F.connected { _ in F.refusal(.invalidRequest) }
        let outcome = await RemoveSpaceFlow.remove(try #require(confirmation(F.work)), choice: .move(into: F.play), store: store)
        #expect(outcome == .failed(ErrorMessage.text(for: ProtocolError(code: .invalidRequest, message: "refused"))))
        let sent = link.ops.count
        let gone = SpaceID(host: F.host, local: "gone")
        var layout = F.layout
        layout.spaces.append(F.space(gone, "Gone"))
        for choice in [RemoveSpaceFlow.Choice.move(into: F.home), .removeProjects] {
            #expect(await RemoveSpaceFlow.remove(try #require(confirmation(gone, layout: layout)), choice: choice, store: store) == .gone)
        }
        #expect(link.ops.count == sent)
        await store.stop()
    }

    // MARK: Removing the projects

    @Test func removingTakesEachProjectThenTheGroupsAndTheSpace() async throws {
        let sessions = [F.session("2", in: F.b, busy: true)]
        let (store, link) = await F.connected(sessions: sessions)
        #expect(await RemoveSpaceFlow.remove(try #require(confirmation(F.work, sessions: sessions)), choice: .removeProjects, store: store) == .removed)
        // Only the named work is forced; worktrees always stay.
        #expect(link.removals == [
            ProjectRemoveParams(projectID: F.b, removeWorktrees: false, force: true),
            ProjectRemoveParams(projectID: F.c, removeWorktrees: false, force: false),
        ])
        #expect(link.ops == [[.deleteGroup(F.group), .deleteSpace(F.work, into: F.home)]])
        await store.stop()
    }

    @Test func aProjectThatCantGoKeepsTheSpaceAndTheRest() async throws {
        let (store, link) = await F.connected { request in
            if case .projectRemove(let params) = request, params.projectID == F.c { F.refusal(.internalError) } else { nil }
        }
        let outcome = await RemoveSpaceFlow.remove(try #require(confirmation(F.work)), choice: .removeProjects, store: store)
        #expect(outcome == .failed(ErrorMessage.text(for: ProtocolError(code: .internalError, message: "refused"))))
        #expect(store.projects.map(\.id) == [F.a, F.c])
        #expect(link.ops.isEmpty)
        await store.stop()
    }

    @Test func workTheQuestionDidntNameIsNeverStopped() async throws {
        let text = "Work started in “b”, so it and the space were kept."
        // The mirror shows it already: nothing is sent.
        let (store, link) = await F.connected(sessions: [F.session("2", in: F.b, busy: true)])
        #expect(await RemoveSpaceFlow.remove(try #require(confirmation(F.work)), choice: .removeProjects, store: store) == .failed(text))
        #expect(link.removals.isEmpty && link.ops.isEmpty)
        await store.stop()
        // Only the daemon knows it yet.
        let (late, lateLink) = await F.connected { _ in F.refusal(.sessionBusy) }
        #expect(await RemoveSpaceFlow.remove(try #require(confirmation(F.work)), choice: .removeProjects, store: late) == .failed(text))
        #expect(lateLink.removals.map(\.force) == [false] && lateLink.ops.isEmpty)
        await late.stop()
    }

    @Test func aProjectMovedOutSinceTheQuestionStays() async throws {
        var moved = F.layout
        moved.projectSpaces[F.c] = F.play
        let (store, link) = await F.connected(layout: moved)
        #expect(await RemoveSpaceFlow.remove(try #require(confirmation(F.work)), choice: .removeProjects, store: store) == .removed)
        #expect(link.removals.map(\.projectID) == [F.b])
        await store.stop()
    }

    @Test func aProjectThatCameInSinceTheQuestionKeepsTheSpace() async throws {
        var grown = F.layout
        grown.projectSpaces[F.a] = F.work
        let (store, link) = await F.connected(layout: grown)
        let outcome = await RemoveSpaceFlow.remove(try #require(confirmation(F.work)), choice: .removeProjects, store: store)
        #expect(outcome == .failed("A project was added to “Work” meanwhile, so the space was kept."))
        #expect(link.removals.map(\.projectID) == [F.b, F.c])
        #expect(link.ops.isEmpty)
        await store.stop()
    }

    /// The other spaces went while the projects were being removed: the last one is never deleted.
    @Test func theLastSpaceLeftIsKept() async throws {
        let only = SidebarLayout(entries: [.project(F.a)], spaces: [F.space(F.home, "Home")], projectSpaces: [F.a: F.home])
        let (store, link) = await F.connected(layout: only)
        let outcome = await RemoveSpaceFlow.remove(try #require(confirmation(F.home)), choice: .removeProjects, store: store)
        #expect(outcome == .failed("“Home” is the last space, so it was kept."))
        #expect(link.ops.isEmpty)
        await store.stop()
    }

    @Test func moreGroupsThanABatchHoldsGoInSeveralTheSpaceLast() async throws {
        var layout = F.layout
        layout.entries += (0..<70).map { .group(SidebarGroup(id: GroupID(host: F.host, local: "g\($0)"), name: "\($0)", space: F.work)) }
        let (store, link) = await F.connected(layout: layout)
        #expect(await RemoveSpaceFlow.remove(try #require(confirmation(F.work, layout: layout)), choice: .removeProjects, store: store) == .removed)
        #expect(link.ops.map(\.count) == [64, 8])
        #expect(link.ops.last?.last == .deleteSpace(F.work, into: F.home))
        await store.stop()
    }

    // MARK: The form's requests

    @Test func aNewSpaceIsCreatedLastWithItsLook() async throws {
        let (store, link) = await F.connected()
        let id = try #require(try await SpaceForm.save(
            SpaceFormRequest(mode: .create), name: "  Side ", icon: .symbol("flask"), color: .purple, store: store))
        #expect(link.ops == [[.createSpace(id, name: "Side", icon: .symbol("flask"), color: .purple, index: 3)]])
        await store.stop()
    }

    @Test func anEditSendsOnlyWhatChanged() async throws {
        let (store, link) = await F.connected()
        let odd = SidebarSpace(id: F.work, name: "Work", icon: .unknown, color: .gray)
        let request = SpaceFormRequest(mode: .edit(odd))
        #expect(try await SpaceForm.save(request, name: "Work ", icon: .unknown, color: .gray, store: store) == nil)
        #expect(link.ops.isEmpty, "nothing changed")
        try await SpaceForm.save(request, name: "Work", icon: .unknown, color: .pink, store: store)
        try await SpaceForm.save(request, name: "Job", icon: .letter, color: .gray, store: store)
        #expect(link.ops == [[.editSpace(F.work, color: .pink)], [.editSpace(F.work, name: "Job", icon: .letter)]])
        await store.stop()
    }

    @Test func anEmptyNewGroupGoesToTheShownSpaceAndOneAroundAProjectStaysInIts() async throws {
        let (store, link) = await F.connected()
        try await GroupNameRules.save(GroupNameRequest(mode: .create(project: nil)), name: "New", space: F.work, store: store)
        try await GroupNameRules.save(GroupNameRequest(mode: .create(project: F.a)), name: "Around", space: F.work, store: store)
        let made = link.ops.compactMap { ops -> (Int, SpaceID?)? in
            if case .createGroup(_, _, let index, _, let space)? = ops.first { (index, space) } else { nil }
        }
        #expect(made.map(\.0) == [2, 0])
        #expect(made.map(\.1) == [F.work, nil])
        await store.stop()
    }
}
