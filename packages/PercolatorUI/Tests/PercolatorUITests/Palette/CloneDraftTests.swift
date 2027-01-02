#if os(macOS)
import AppKit
#endif
import Foundation
import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

private struct Refusal: Error {}

/// A host that clones: what it was asked, and its list as the test sets it.
@MainActor private final class CloneHost {
    nonisolated static let host = HostID(rawValue: "mac")
    nonisolated static let main = SpaceID(host: host, local: "main")
    nonisolated static let work = SpaceID(host: host, local: "work")

    struct Start: Equatable {
        var url: String
        var parent: String
        var space: SpaceID?
    }

    var clones: [ProjectClone] = []
    var starts: [Start] = []
    var cancelled: [String] = []
    var checks: [String] = []
    var failure: (any Error)?
    var state = HostDestination.State.newFolder
    var checkFailure: (any Error)?
    var projects: [Project] = []
    var followers: [String: @MainActor (ProjectClone?) -> Void] = [:]
    var holdsFolder = false
    var heldFolder: CheckedContinuation<Void, Never>?
    let clock = ManualClock()

    func placement() -> ProjectPlacement {
        ProjectPlacement(
            spaces: { [SidebarSpace(id: Self.main, name: "Main"), SidebarSpace(id: Self.work, name: "Work")] }, suggested: { Self.main },
            defaultFolder: { space in
                await self.holdFolder()
                return HostDirectory(path: space == Self.work ? "/h/Work" : "/h/Code", home: "/h", parent: "/h", entries: [], places: ["/h"], projectFolders: [])
            })
    }

    func draft(address: String = "") -> CloneDraft {
        CloneDraft(
            address: address, hostName: "Studio", isLocal: false, placement: placement(),
            source: CloneDraft.Source(
                clones: { self.clones },
                start: { url, parent, space in
                    self.starts.append(Start(url: url, parent: parent, space: space))
                    if let failure = self.failure { throw failure }
                    let clone = ProjectClone(id: "\(self.starts.count)", url: url, path: parent + "/widgets", space: space)
                    self.clones.append(clone)
                    return clone
                },
                cancel: { id in
                    if let failure = self.failure { throw failure }
                    self.cancelled.append(id)
                    self.clones.removeAll { $0.id == id }
                },
                follow: { self.followers[$0] = $1 }, project: { id in self.projects.first { $0.id == id } },
                browse: { _ in HostDirectory(path: "/h/Code", home: "/h", parent: "/h", entries: [], places: ["/h"], projectFolders: []) },
                check: { try await self.check(parent: $0, name: $1, opened: $2) }),
            clock: clock)
    }

    private func holdFolder() async {
        if holdsFolder { await withCheckedContinuation { heldFolder = $0 } }
    }

    private func check(parent: String, name: String?, opened: String?) throws -> HostDestination {
        checks.append("\(parent)/\(name ?? "")\(opened == nil ? "" : " opened")")
        if let checkFailure { throw checkFailure }
        return HostDestination(path: "\(parent)/\(name ?? "")", parent: parent, home: "/h", state: state)
    }

    /// A draft whose destination was answered: ready to clone.
    func ready(_ address: String = "acme/widgets") async -> CloneDraft {
        let draft = draft(address: address)
        await draft.start()
        await answer(draft)
        return draft
    }

    func answer(_ draft: CloneDraft) async {
        await clock.waitForSleepers()
        clock.advance(by: .milliseconds(200))
        #expect(await waitFor { draft.destination.answer != nil || draft.destination.error != nil })
    }

    /// The host's list as clone `id` ends.
    func end(_ id: String, _ phase: ProjectClone.Phase, project: Project? = nil, failure: ProjectCloneFailure? = nil) {
        guard let index = clones.firstIndex(where: { $0.id == id }) else { return }
        clones[index].phase = phase
        clones[index].projectID = project?.id
        clones[index].failure = failure
        followers.removeValue(forKey: id)?(clones[index])
    }

    static let project = Project(id: ProjectID(host: host, local: "w"), name: "Widgets", path: "/h/Code/widgets", isGitRepository: true)
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct CloneDraftTests {
    @Test func returnClonesTheAddressWhereThePlacementSays() async {
        let host = CloneHost()
        let draft = await host.ready(" acme/widgets ")
        #expect(draft.canClone)
        #expect(await draft.commit())
        #expect(host.starts == [.init(url: "https://github.com/acme/widgets", parent: "/h/Code", space: CloneHost.main)])
        #expect(draft.screen == .running(host.clones[0]))
        #expect(draft.spaceName(of: host.clones[0]) == "Main")
        #expect(await !draft.commit(), "↵ does nothing while it runs")
        host.clones[0].phase = .receiving
        #expect(draft.screen == .running(host.clones[0]))
    }

    @Test func nothingIsClonedWithoutAnAddressOrWhereItCantGo() async {
        let host = CloneHost()
        let empty = host.draft()
        await empty.start()
        #expect(await !empty.commit())
        #expect(host.checks.isEmpty, "asked about a folder without a name")
        host.state = .notEmpty
        let refused = await host.ready()
        #expect(!refused.canClone)
        #expect(await !refused.commit())
        #expect(refused.destination.status(hostName: "Studio")?.isProblem == true)
        #expect(host.starts.isEmpty)
    }

    @Test func aRefusalStaysUntilTheAddressChanges() async {
        let host = CloneHost()
        let draft = await host.ready()
        host.failure = Refusal()
        #expect(await !draft.commit())
        #expect(draft.refusal != nil && draft.screen == .form && !draft.isStarting)
        draft.address = "acme/other"
        #expect(draft.refusal == nil)
    }

    @Test func theProjectIsHandedOverWhenItIsThere() async {
        let host = CloneHost()
        var cloned: [Project] = []
        let draft = await host.ready()
        draft.onCloned = { cloned.append($0); #expect(draft.shows($1)) }
        draft.onFailed = { _, _ in Issue.record("failed") }
        #expect(await draft.commit())
        host.projects = [CloneHost.project]
        host.end("1", .finished, project: CloneHost.project)
        #expect(cloned == [CloneHost.project])
        #expect(draft.screen == .form)
    }

    @Test func aFailureIsShownAndTriedAgain() async {
        let host = CloneHost()
        var failures: [CloneText.Failure] = []
        let draft = await host.ready()
        draft.onFailed = { failures.append($0); #expect(draft.shows($1)) }
        #expect(await draft.commit())
        host.end("1", .failed, failure: ProjectCloneFailure(kind: .signIn))
        #expect(failures.map(\.commands) == [["gh auth login", "gh auth setup-git"]])
        #expect(draft.screen == .failed(host.clones[0]))
        // The form may say something else by now.
        draft.address = "acme/other"
        await draft.placement.choose(space: CloneHost.work)
        #expect(await draft.commit())
        #expect(host.starts.last == .init(url: "https://github.com/acme/widgets", parent: "/h/Code", space: CloneHost.main))
        #expect(host.cancelled == ["1"], "the old failure is done with")
        #expect(draft.screen == .running(host.clones[0]))
    }

    @Test func aRetryThatIsRefusedKeepsTheFailure() async {
        let host = CloneHost()
        let draft = await host.ready()
        #expect(await draft.commit())
        host.end("1", .failed, failure: ProjectCloneFailure(kind: .network))
        host.failure = Refusal()
        #expect(await !draft.commit())
        #expect(draft.screen == .failed(host.clones[0]) && draft.refusal != nil)
        #expect(host.cancelled.isEmpty)
    }

    @Test func cancelBringsTheFormBackAsItWas() async {
        let host = CloneHost()
        let draft = await host.ready()
        #expect(await draft.commit())
        await draft.cancel(host.clones[0])
        #expect(host.cancelled == ["1"])
        #expect(draft.screen == .form && draft.address == "acme/widgets")
        // The folder may be there or gone: asked again.
        await host.answer(draft)
        #expect(draft.canClone)
    }

    @Test func aCancelThatFailsKeepsTheCloneShown() async {
        let host = CloneHost()
        let draft = await host.ready()
        #expect(await draft.commit())
        host.failure = Refusal()
        await draft.cancel(host.clones[0])
        #expect(draft.screen == .running(host.clones[0]) && draft.refusal != nil)
    }

    /// A palette opened again shows what goes on; a finished one is no news.
    @Test func aNewFormShowsTheHostsNewestCloneThatRunsOrFailed() async {
        let host = CloneHost()
        host.clones = [
            ProjectClone(id: "a", url: "https://example.com/a", path: "/h/a", phase: .receiving),
            ProjectClone(id: "b", url: "https://example.com/b", path: "/h/b", phase: .failed),
            ProjectClone(id: "c", url: "https://example.com/c", path: "/h/c", phase: .finished),
        ]
        let draft = host.draft()
        #expect(draft.screen == .failed(host.clones[1]))
        // Back: filled in with what failed.
        await draft.dismiss(host.clones[1])
        #expect(host.cancelled == ["b"])
        #expect(draft.screen == .form && draft.address == "https://example.com/b")
        // Opened for an address: the form, whatever the host is doing.
        #expect(host.draft(address: "acme/widgets").screen == .form)
    }

    @Test func anotherIsClonedBesideARunningOne() async {
        let host = CloneHost()
        let draft = await host.ready()
        #expect(await draft.commit())
        draft.cloneAnother()
        #expect(draft.screen == .form && draft.address.isEmpty)
        draft.address = "acme/other"
        await host.answer(draft)
        #expect(await draft.commit())
        #expect(host.starts.map(\.url) == ["https://github.com/acme/widgets", "https://github.com/acme/other"])
        #expect(draft.screen == .running(host.clones[1]))
        // The first one's end isn't what the person watches.
        var unwatched = 0
        draft.onFailed = { if !draft.shows($1) { unwatched += 1 } }
        host.end("1", .failed, failure: ProjectCloneFailure(kind: .network))
        #expect(unwatched == 1)
        #expect(draft.screen == .running(host.clones[1]))
    }

    /// Another space's folder is on its way: cloning now would use the last one's.
    @Test func nothingIsClonedWhileTheSpacesFolderIsFound() async {
        let host = CloneHost()
        let draft = await host.ready()
        host.holdsFolder = true
        let choose = Task { await draft.placement.choose(space: CloneHost.work) }
        #expect(await waitFor { host.heldFolder != nil })
        #expect(!draft.canClone)
        host.heldFolder?.resume()
        _ = await choose.value
        #expect(!draft.canClone, "the answer is about the last folder")
        draft.destination.update(name: "widgets")
        await host.answer(draft)
        #expect(await draft.commit())
        #expect(host.starts == [.init(url: "https://github.com/acme/widgets", parent: "/h/Work", space: CloneHost.work)])
    }

    /// The clone outlives the palette: it still reports where nothing else holds its form.
    @Test func theFormLivesUntilItsCloneEnds() async {
        let host = CloneHost()
        host.projects = [CloneHost.project]
        var cloned = 0
        weak var gone: CloneDraft?
        do {
            let draft = await host.ready()
            draft.onCloned = { _, _ in cloned += 1 }
            #expect(await draft.commit())
            gone = draft
        }
        #expect(gone != nil)
        host.end("1", .finished, project: CloneHost.project)
        #expect(cloned == 1)
        #expect(await waitFor { gone == nil })
    }

    @Test func thePickerStartsAtTheLocationAndItsChoiceIsCheckedAgain() async {
        let host = CloneHost()
        let draft = await host.ready()
        draft.makePicker().onChosen?("/h/Else")
        #expect(draft.placement.location == "/h/Else" && draft.placement.isLocationChosen)
        await host.answer(draft)
        #expect(host.checks == ["/h/Code/widgets", "/h/Else/widgets opened"])
    }
}

@MainActor @Suite(.timeLimit(.minutes(1))) struct PlacementCheckTests {
    /// Typing asks once, for the last name; the same name and place aren't asked about again.
    @Test func typingAsksOnceItStops() async {
        let host = CloneHost()
        let draft = await host.ready()
        for name in ["a", "ab", "abc"] { draft.address = "acme/\(name)" }
        #expect(draft.destination.answer == nil && !draft.destination.allows)
        await host.answer(draft)
        draft.address = "ACME/abc"
        #expect(draft.destination.answer != nil, "the folder's name is the same")
        #expect(host.checks == ["/h/Code/widgets", "/h/Code/abc"])
    }

    @Test func aFolderMacOSGuardsIsCheckedAsItIsConfirmed() async {
        let host = CloneHost()
        host.state = .unchecked
        #expect(await host.ready().canClone)
    }

    @Test func aFailedCheckSaysSoAndIsAskedAgain() async {
        let host = CloneHost()
        host.checkFailure = Refusal()
        let draft = await host.ready()
        #expect(!draft.canClone && draft.destination.status(hostName: "Studio")?.isProblem == true)
        host.checkFailure = nil
        draft.destination.recheck()
        #expect(draft.destination.status(hostName: "Studio") == nil)
        await host.answer(draft)
        #expect(draft.canClone)
    }
}

#if os(macOS)
/// The form, a running clone and a failed one laid out as the Mac and iOS draw them. Their clicks: `CloneProjectUITests` (Mac),
/// `PaletteFormsUITests` (iOS).
@MainActor @Suite(.timeLimit(.minutes(1))) struct CloneViewHostedTests {
    @Test(arguments: [PaletteGeometry.mac, .touch])
    func everyScreenLaysOutAtEitherGeometry(geometry: PaletteGeometry) async {
        let host = CloneHost()
        let draft = await host.ready()
        func height() -> CGFloat {
            let view = CloneView(draft: draft, chooseSpace: { _ in }, chooseLocation: { _ in })
                .environment(\.paletteGeometry, geometry).frame(width: 400)
            let hosting = NSHostingView(rootView: view)
            let window = TestWindow(width: 400, height: 500)
            window.contentView = hosting
            hosting.layoutSubtreeIfNeeded()
            defer { window.contentView = nil }
            return hosting.fittingSize.height
        }
        #expect(height() > 0)
        #expect(await draft.commit())
        (host.clones[0].phase, host.clones[0].percent) = (.receiving, 40)
        #expect(draft.screen == .running(host.clones[0]))
        #expect(height() > 0)
        host.end("1", .failed, failure: ProjectCloneFailure(kind: .signIn, message: "denied", leftFiles: true))
        #expect(draft.screen == .failed(host.clones[0]))
        #expect(height() > 0)
    }
}
#endif
