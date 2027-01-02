import Foundation
import Synchronization
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@MainActor @Suite(.timeLimit(.minutes(1))) struct HostBrowserModelTests {
    nonisolated static let host = HostID(rawValue: "mac")
    nonisolated static let projectID = ProjectID(host: host, local: "p")

    /// A fake host: `/h` (home) holds `Code` and `slow`; `/h/Code` holds `arbor` (a project) and `dotfiles`.
    /// `/h/slow` suspends until `release()` so tests can interleave loads.
    final class FakeHost: Sendable {
        let requests = Mutex<[String?]>([])
        let failing = Mutex<Set<String>>([])
        let parked = Mutex<CheckedContinuation<Void, Never>?>(nil)

        func browse(_ path: String?) async throws -> HostDirectory {
            requests.withLock { $0.append(path) }
            if path == "/h/slow" {
                await withCheckedContinuation { continuation in parked.withLock { $0 = continuation } }
            }
            return try lookup(path)
        }

        func release() {
            parked.withLock { $0 }?.resume()
        }

        var isParked: Bool { parked.withLock { $0 != nil } }

        private func lookup(_ path: String?) throws -> HostDirectory {
            let resolved = path ?? "/h/Code"
            if failing.withLock({ $0.contains(resolved) }) { throw ProtocolError(code: .permissionDenied, message: "no") }
            switch resolved {
            case "/h": return HostDirectory(path: "/h", home: "/h", parent: "/", entries: [HostEntry(name: "Code"), HostEntry(name: "slow")], places: ["/h"], projectFolders: [])
            case "/h/slow": return HostDirectory(path: "/h/slow", home: "/h", parent: "/h", entries: [], places: ["/h"], projectFolders: [])
            case "/h/Code/arbor":
                return HostDirectory(path: resolved, home: "/h", parent: "/h/Code", projectID: HostBrowserModelTests.projectID, entries: [], places: ["/h"], projectFolders: [])
            case "/h/Code/arbor/src":
                return HostDirectory(
                    path: resolved, home: "/h", parent: "/h/Code/arbor",
                    repository: HostRepository(path: "/h/Code/arbor", projectID: HostBrowserModelTests.projectID),
                    entries: [HostEntry(name: "lib"), HostEntry(name: "vendor", isRepo: true), HostEntry(name: "locked", unreadable: true)],
                    places: ["/h"], projectFolders: []
                )
            case "/h/Code/dotfiles":
                return HostDirectory(
                    path: resolved, home: "/h", parent: "/h/Code", repository: HostRepository(path: resolved),
                    entries: [HostEntry(name: "zsh")], places: ["/h"], projectFolders: []
                )
            case "/h/Code/dotfiles/zsh":
                return HostDirectory(
                    path: resolved, home: "/h", parent: "/h/Code/dotfiles", repository: HostRepository(path: "/h/Code/dotfiles"),
                    entries: [], places: ["/h"], projectFolders: []
                )
            default:
                return HostDirectory(
                    path: resolved, home: "/h", parent: "/h",
                    entries: [HostEntry(name: "arbor", isRepo: true, projectID: HostBrowserModelTests.projectID), HostEntry(name: "dotfiles", isRepo: true), HostEntry(name: "locked", unreadable: true)],
                    places: ["/h"], projectFolders: [ProjectFolder(path: "/h/Code", count: 1)]
                )
            }
        }
    }

    private func model(_ host: FakeHost = FakeHost()) -> HostBrowserModel {
        HostBrowserModel { path in try await host.browse(path) }
    }

    @Test func startsWhereTheDaemonSaysAndTargetsTheCurrentFolder() async {
        let model = model()
        await model.start()
        #expect(model.directory?.path == "/h/Code")
        #expect(model.target == .add(path: "/h/Code", name: "Code"))
        #expect(!model.canGoBack)
    }

    private func selectingModel(_ host: FakeHost = FakeHost()) -> HostBrowserModel {
        HostBrowserModel(selectsEntry: true) { path in try await host.browse(path) }
    }

    @Test func aSelectingBrowserFocusesTheFirstEntryOfEveryFolderItLoads() async {
        let model = selectingModel()
        await model.start()
        #expect(model.selection == "arbor")
        await model.open("/h/Code/dotfiles")
        #expect(model.selection == "zsh")
    }

    @Test func aSelectingBrowserLeavesAnEmptyFolderWithoutSelection() async {
        let model = selectingModel()
        await model.open("/h/Code/arbor")
        #expect(model.selection == nil)
        #expect(model.target == .existing(Self.projectID, name: "arbor"))
    }

    @Test func goingUpOrBackFocusesTheFolderJustLeft() async {
        let model = selectingModel()
        await model.start()
        model.selection = "dotfiles"
        await model.open(entry: HostEntry(name: "dotfiles", isRepo: true), in: "/h/Code")
        #expect(model.selection == "zsh")
        await model.open("/h/Code")  // up
        #expect(model.selection == "dotfiles")
        await model.goBack()
        #expect(model.directory?.path == "/h/Code/dotfiles")
        await model.goBack()
        #expect(model.selection == "dotfiles", "back lands on the folder that was open")
    }

    /// #1725: the chosen space moves the starting folder, never a folder the person opened or picked.
    @Test func restartingAsksAgainOnlyUntilThePersonMoves() async {
        let host = FakeHost()
        let model = selectingModel(host)
        await model.start()
        #expect(!model.personMoved)
        await model.restart()
        #expect(host.requests.withLock { $0 } == [nil, nil])
        #expect(!model.canGoBack)
        model.selection = "dotfiles"
        #expect(model.personMoved)
        await model.restart()
        model.selection = "arbor"
        #expect(model.personMoved, "the row that came up selected, picked")
        await model.openSelected()
        await model.goBack()
        #expect(model.personMoved)
        await model.restart()
        #expect(host.requests.withLock { $0 } == [nil, nil, "/h/Code/arbor", "/h/Code"])
    }

    @Test func aFolderBeingOpenedOrRefusedCountsAsMoved() async {
        let host = FakeHost()
        let model = model(host)
        await model.start()
        let opening = Task { await model.open("/h/slow") }
        #expect(await waitFor { host.isParked })
        #expect(model.personMoved)
        host.release()
        await opening.value
        let failing = FakeHost()
        failing.failing.withLock { _ = $0.insert("/h") }
        let refused = self.model(failing)
        await refused.start()
        await refused.open("/h")
        #expect(refused.error != nil && refused.personMoved)
    }

    @Test func theParentFolderIsTheSelectedEntryElseTheFolderShown() async {
        let model = model()
        #expect(model.parentFolder == nil)
        await model.start()
        #expect(model.parentFolder == "/h/Code")
        model.selection = "dotfiles"
        #expect(model.parentFolder == "/h/Code/dotfiles")
        model.selection = "locked"
        #expect(model.parentFolder == nil)
        await model.openSelected()
        #expect(model.directory?.path == "/h/Code")
        await model.openEnclosing()
        #expect(model.directory?.path == "/h")
    }

    @Test func aPlainBrowserStillLoadsWithNoSelection() async {
        let model = model()
        await model.start()
        #expect(model.selection == nil)
    }

    @Test func arrowSelectionStartsAtTheEdgeAndClamps() async {
        let model = model()
        await model.start()  // entries: arbor, dotfiles, locked
        model.moveSelection(by: 1)
        #expect(model.selection == "arbor")
        model.moveSelection(by: 1)
        model.moveSelection(by: 1)
        model.moveSelection(by: 1)
        #expect(model.selection == "locked")
        model.moveSelection(by: -1)
        #expect(model.selection == "dotfiles")
        model.selection = nil
        model.moveSelection(by: -1)
        #expect(model.selection == "locked")
    }

    @Test func arrowSelectionInAnEmptyFolderDoesNothing() async {
        let model = model()
        await model.open("/h/Code/arbor")
        model.moveSelection(by: 1)
        #expect(model.selection == nil)
    }

    @Test func selectionPicksTheTargetAndExistingProjectsAreNotAddable() async {
        let model = model()
        await model.start()
        model.selection = "dotfiles"
        #expect(model.target == .add(path: "/h/Code/dotfiles", name: "dotfiles"))
        model.selection = "arbor"
        #expect(model.target == .existing(Self.projectID, name: "arbor"))
        model.selection = "locked"
        #expect(model.target == .none)
    }

    /// #1727: only a folder outside git may hold repositories worth offering.
    @Test func thePlainFolderIsATargetOutsideAnyRepository() async {
        let fake = FakeHost()
        let model = HostBrowserModel(browse: fake.browse)
        #expect(model.plainFolder == nil)
        await model.start(at: "/h")
        #expect(model.plainFolder == "/h")
        model.selection = "Code"
        #expect(model.plainFolder == "/h/Code")
        for path in ["/h/Code/arbor", "/h/Code/arbor/src", "/h/Code/dotfiles"] {
            await model.open(path)
            #expect(model.plainFolder == nil, "\(path)")
        }
        model.selection = "zsh"
        #expect(model.plainFolder == nil, "a folder in a repository")
    }

    @Test func insideAProjectTheCurrentFolderIsExisting() async {
        let model = model()
        await model.start()
        await model.open(entry: HostEntry(name: "arbor", isRepo: true, projectID: Self.projectID), in: "/h/Code")
        #expect(model.directory?.path == "/h/Code/arbor")
        #expect(model.target == .existing(Self.projectID, name: "arbor"))
    }

    @Test func insideARepoTheCurrentFolderTargetsTheRepoRoot() async {
        let model = model()
        await model.open("/h/Code/dotfiles/zsh")
        #expect(model.target == .add(path: "/h/Code/dotfiles", name: "dotfiles"))
        #expect(model.containingRepository == "dotfiles")
        await model.open("/h/Code/arbor/src")
        #expect(model.target == .existing(Self.projectID, name: "arbor"))
        #expect(model.containingRepository == "arbor")
    }

    @Test func atARepoRootTheRootIsTheTargetWithoutANote() async {
        let model = model()
        await model.open("/h/Code/dotfiles")
        #expect(model.target == .add(path: "/h/Code/dotfiles", name: "dotfiles"))
        #expect(model.containingRepository == nil)
        model.selection = "zsh"
        #expect(model.target == .add(path: "/h/Code/dotfiles", name: "dotfiles"), "a plain subfolder targets the root")
        #expect(model.containingRepository == "dotfiles")
    }

    @Test func insideARepoAPlainEntryTargetsTheRootAndANestedRepoItself() async {
        let model = model()
        await model.open("/h/Code/arbor/src")
        model.selection = "lib"
        #expect(model.target == .existing(Self.projectID, name: "arbor"))
        #expect(model.containingRepository == "arbor")
        model.selection = "vendor"
        #expect(model.target == .add(path: "/h/Code/arbor/src/vendor", name: "vendor"))
        #expect(model.containingRepository == nil)
        model.selection = "locked"
        #expect(model.target == .none)
        #expect(model.containingRepository == nil)
    }

    @Test func outsideARepoThereIsNoNote() async {
        let model = model()
        await model.start()
        #expect(model.containingRepository == nil)
        model.selection = "dotfiles"
        #expect(model.containingRepository == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func addIsOffWhileLoadingOrShowingAnError() async {
        let host = FakeHost()
        let model = model(host)
        await model.start()
        #expect(model.canAdd)
        model.selection = "arbor"
        #expect(!model.canAdd, "an existing project")
        model.selection = nil
        let loading = Task { await model.open("/h/slow") }
        while !host.isParked { await Task.yield() }
        #expect(model.isLoading)
        #expect(!model.canAdd)
        host.release()
        await loading.value
        #expect(model.canAdd)
        host.failing.withLock { $0 = ["/h"] }
        await model.open("/h")
        #expect(model.error != nil)
        #expect(!model.canAdd)
    }

    @Test func backAndForwardWalkTheHistory() async {
        let model = model()
        await model.start()
        await model.open("/h")
        #expect(model.canGoBack && !model.canGoForward)
        await model.goBack()
        #expect(model.directory?.path == "/h/Code")
        #expect(model.canGoForward)
        await model.goForward()
        #expect(model.directory?.path == "/h")
        await model.open("/h")
        #expect(model.canGoBack && !model.canGoForward, "opening the current folder again isn't a step")
    }

    @Test func unreadableEntriesDontOpen() async {
        let host = FakeHost()
        let model = model(host)
        await model.start()
        await model.open(entry: HostEntry(name: "locked", unreadable: true), in: "/h/Code")
        #expect(model.directory?.path == "/h/Code")
        #expect(host.requests.withLock { $0 } == [nil])
    }

    /// Chevron + double-click fire several opens of one entry: once the first landed, the rest don't descend again.
    @Test func repeatingAnEntryOpenAfterItLandedDoesNotDescendFurther() async {
        let host = FakeHost()
        let model = model(host)
        await model.start()
        let dotfiles = HostEntry(name: "dotfiles", isRepo: true)
        await model.open(entry: dotfiles, in: "/h/Code")
        await model.open(entry: dotfiles, in: "/h/Code")
        await model.open(entry: dotfiles, in: "/h/Code")
        #expect(model.directory?.path == "/h/Code/dotfiles")
        #expect(model.error == nil)
        #expect(host.requests.withLock { $0 } == [nil, "/h/Code/dotfiles"])
        await model.goBack()
        #expect(model.directory?.path == "/h/Code")
        #expect(!model.canGoBack, "one history step")
    }

    @Test(.timeLimit(.minutes(1)))
    func repeatingAnEntryOpenWhileItLoadsLandsOnce() async {
        let host = FakeHost()
        let model = model(host)
        await model.start()
        await model.open("/h")
        let slow = HostEntry(name: "slow")
        let first = Task { await model.open(entry: slow, in: "/h") }
        while !host.isParked { await Task.yield() }
        await model.open(entry: slow, in: "/h")
        host.release()
        await first.value
        #expect(model.directory?.path == "/h/slow")
        #expect(!model.isLoading)
        #expect(host.requests.withLock { $0 } == [nil, "/h", "/h/slow"])
        await model.goBack()
        #expect(model.directory?.path == "/h")
        await model.goBack()
        #expect(model.directory?.path == "/h/Code")
        #expect(!model.canGoBack)
    }

    @Test func aFailedLoadKeepsTheErrorAndRetryTriesTheSamePath() async {
        let host = FakeHost()
        host.failing.withLock { $0 = ["/h"] }
        let model = model(host)
        await model.start()
        await model.open("/h")
        #expect((model.error as? ProtocolError)?.code == .permissionDenied)
        #expect(model.directory?.path == "/h/Code", "the last good folder stays shown")
        host.failing.withLock { $0 = [] }
        await model.retry()
        #expect(model.error == nil)
        #expect(model.directory?.path == "/h")
        #expect(host.requests.withLock { $0 } == [nil, "/h", "/h"])
    }

    @Test(.timeLimit(.minutes(1)))
    func aSupersededLoadDoesntOverwriteANewerOne() async {
        let host = FakeHost()
        let model = model(host)
        await model.start()
        let slow = Task { await model.open("/h/slow") }
        while !host.isParked { await Task.yield() }
        await model.open("/h")
        #expect(model.directory?.path == "/h")
        #expect(!model.isLoading)
        host.release()
        await slow.value
        #expect(model.directory?.path == "/h", "the late answer for /h/slow is dropped")
        #expect(!model.isLoading)
        #expect(model.error == nil)
    }

    @Test func aFailedOpenLeavesTheHistoryAlone() async {
        let host = FakeHost()
        let model = model(host)
        await model.start()
        host.failing.withLock { $0 = ["/h"] }
        await model.open("/h")
        #expect(model.error != nil)
        #expect(!model.canGoBack && !model.canGoForward)
        host.failing.withLock { $0 = [] }
        await model.open("/h")
        await model.goBack()
        #expect(model.directory?.path == "/h/Code")
        #expect(!model.canGoBack)
    }

    @Test func aFailedBackKeepsTheEntryAndForward() async {
        let host = FakeHost()
        let model = model(host)
        await model.start()
        await model.open("/h")
        host.failing.withLock { $0 = ["/h/Code"] }
        await model.goBack()
        #expect(model.error != nil)
        #expect(model.directory?.path == "/h")
        #expect(model.canGoBack && !model.canGoForward)
        host.failing.withLock { $0 = [] }
        await model.goBack()
        #expect(model.directory?.path == "/h/Code")
        #expect(model.canGoForward && !model.canGoBack)
    }

    @Test(.timeLimit(.minutes(1)))
    func aSupersededOpenPushesTheStartFolderOnce() async {
        let host = FakeHost()
        let model = model(host)
        await model.start()
        let slow = Task { await model.open("/h/slow") }
        while !host.isParked { await Task.yield() }
        await model.open("/h")
        host.release()
        await slow.value
        await model.goBack()
        #expect(model.directory?.path == "/h/Code")
        #expect(!model.canGoBack)
    }

    @Test func retryAfterAFailedOpenStillPushesTheOrigin() async {
        let host = FakeHost()
        let model = model(host)
        await model.start()
        host.failing.withLock { $0 = ["/h"] }
        await model.open("/h")
        host.failing.withLock { $0 = [] }
        await model.retry()
        #expect(model.directory?.path == "/h")
        #expect(model.canGoBack)
        await model.goBack()
        #expect(model.directory?.path == "/h/Code")
        #expect(!model.canGoBack)
    }

    @Test func retryAfterAFailedBackCommitsTheStep() async {
        let host = FakeHost()
        let model = model(host)
        await model.start()
        await model.open("/h")
        host.failing.withLock { $0 = ["/h/Code"] }
        await model.goBack()
        host.failing.withLock { $0 = [] }
        await model.retry()
        #expect(model.directory?.path == "/h/Code")
        #expect(!model.canGoBack && model.canGoForward)
        await model.goForward()
        #expect(model.directory?.path == "/h")
        #expect(model.canGoBack && !model.canGoForward)
    }

    @Test func aFailedForwardLeavesHistoryAndRetryCommitsIt() async {
        let host = FakeHost()
        let model = model(host)
        await model.start()
        await model.open("/h")
        await model.goBack()
        host.failing.withLock { $0 = ["/h"] }
        await model.goForward()
        #expect(model.error != nil)
        #expect(model.directory?.path == "/h/Code")
        #expect(!model.canGoBack && model.canGoForward)
        host.failing.withLock { $0 = [] }
        await model.retry()
        #expect(model.directory?.path == "/h")
        #expect(model.canGoBack && !model.canGoForward)
    }

    @Test func retryWithoutAnErrorDoesNothing() async {
        let host = FakeHost()
        let model = model(host)
        await model.start()
        await model.open("/h")
        await model.retry()
        #expect(host.requests.withLock { $0 } == [nil, "/h"])
        await model.goBack()
        #expect(model.directory?.path == "/h/Code")
        #expect(!model.canGoBack, "a stray retry pushed the shown folder again")
    }

    @Test func aCancelledBrowseIsNotAnError() async {
        let model = HostBrowserModel { _ in throw CancellationError() }
        await model.start()
        #expect(model.error == nil)
        #expect(!model.isLoading)
    }

    @Test func openingTheShownFolderDismissesAnErrorWithoutALoad() async {
        let host = FakeHost()
        let model = model(host)
        await model.start()
        host.failing.withLock { $0 = ["/h"] }
        await model.open("/h")
        #expect(model.error != nil)
        await model.open("/h/Code")
        #expect(model.error == nil)
        #expect(!model.canGoBack)
        #expect(host.requests.withLock { $0 } == [nil, "/h"])
        await model.open("/h/Code")
        #expect(host.requests.withLock { $0 } == [nil, "/h"])
    }

    @Test func crumbsStartAtHomeInsideItElseAtRoot() {
        #expect(HostBrowserModel.crumbs(for: "/h/Code/x", home: "/h") == [
            .init(name: nil, path: "/h"), .init(name: "Code", path: "/h/Code"), .init(name: "x", path: "/h/Code/x"),
        ])
        #expect(HostBrowserModel.crumbs(for: "/h", home: "/h") == [.init(name: nil, path: "/h")])
        #expect(HostBrowserModel.crumbs(for: "/Volumes/T7", home: "/h") == [
            .init(name: "/", path: "/"), .init(name: "Volumes", path: "/Volumes"), .init(name: "T7", path: "/Volumes/T7"),
        ])
        #expect(HostBrowserModel.crumbs(for: "/hx", home: "/h").first == .init(name: "/", path: "/"))
    }

    @Test func displayPathAbbreviatesHome() {
        #expect(HostBrowserModel.displayPath("/h/Code", home: "/h") == "~/Code")
        #expect(HostBrowserModel.displayPath("/h", home: "/h") == "~")
        #expect(HostBrowserModel.displayPath("/hx", home: "/h") == "/hx")
    }

    /// #544: the risk is the target's, whichever folder Add would add.
    @Test func theRiskIsTheTargets() async {
        func directory(_ path: String, repository: HostRepository? = nil, project: ProjectID? = nil, risk: FolderRisk? = nil) -> HostDirectory {
            HostDirectory(
                path: path, home: "/h", parent: "/", projectID: project, repository: repository,
                entries: [
                    HostEntry(name: "Desktop", risk: .iCloud), HostEntry(name: "Code"), HostEntry(name: "repo", isRepo: true),
                    HostEntry(name: "known", projectID: Self.projectID, risk: .iCloud), HostEntry(name: "locked", unreadable: true, risk: .iCloud),
                ],
                places: [], projectFolders: [], risk: risk)
        }
        func risks(_ directory: HostDirectory) async -> [FolderRisk?] {
            let model = HostBrowserModel { _ in directory }
            #expect(model.risk == nil, "nothing loaded")
            await model.start()
            return [nil, "Desktop", "Code", "repo", "known", "locked"].map { model.selection = $0; return model.risk }
        }
        #expect(await risks(directory("/h", risk: .home)) == [.home, .iCloud, nil, nil, nil, nil])
        // Inside a repo at home a plain folder adds home; a repo of its own adds itself.
        let dotfiles = HostRepository(path: "/h", risk: .home)
        #expect(await risks(directory("/h/x", repository: dotfiles)) == [.home, .home, .home, nil, nil, nil])
        // Already projects: nothing is added.
        let known = HostRepository(path: "/h", projectID: Self.projectID, risk: .home)
        #expect(await risks(directory("/h/x", repository: known)) == [nil, nil, nil, nil, nil, nil])
        #expect(await risks(directory("/h", project: Self.projectID, risk: .home)).first == .some(nil))
    }
}
