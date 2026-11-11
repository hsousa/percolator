import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@MainActor
@Suite(.timeLimit(.minutes(1))) struct FileTreeModelTests {
    static let session = SessionID(host: HostID(rawValue: "h"), local: "s")
    static let readme = FileContent.text("hello\n", truncated: false, size: 6)
    static let main = FileContent.text("let a = 1\n", truncated: false, size: 10)

    static func dir(_ name: String, ignored: Bool = false) -> FileEntry { FileEntry(name: name, kind: .dir, ignored: ignored) }
    static func file(_ name: String) -> FileEntry { FileEntry(name: name, kind: .file, size: 1) }

    static let tree: [String: [FileEntry]] = [
        "": [dir("Sources"), dir("build", ignored: true), file("README.md")],
        "Sources": [dir("App"), file("main.swift")],
        "Sources/App": [file("App.swift")],
        "build": [],
    ]

    /// `Sources/{App/, main.swift}`, `build/` (ignored), `README.md`, followed live through `feed`.
    @MainActor private struct Rig {
        let source: FakeFilesSource
        let files: FilesSession
        let feed: AsyncStream<FilesChanged>.Continuation

        func changed(_ dirs: [String]) { feed.yield(FilesChanged(sessionID: FileTreeModelTests.session, dirs: dirs)) }

        func end() async {
            feed.finish()
            await files.stop()
        }
    }

    private func rig(tree: [String: [FileEntry]] = Self.tree) async -> Rig {
        let source = FakeFilesSource()
        source.setTree(tree)
        source.setContent(Self.readme, for: "README.md")
        source.setContent(Self.main, for: "Sources/main.swift")
        let (events, feed) = AsyncStream.makeStream(of: FilesChanged.self)
        source.enqueue(.stream(events))
        let files = FilesSession(session: Self.session, source: { source }, sleep: { _ in try await Task.sleep(for: .milliseconds(5)) })
        files.start()
        await waitUntil { files.listings[""] != nil }
        return Rig(source: source, files: files, feed: feed)
    }

    private func waitUntil(_ condition: @MainActor () -> Bool) async {
        for _ in 0 ..< 500 where !condition() { do { try await Task.sleep(for: .milliseconds(10)) } catch { break } }
    }

    private func row(_ model: FileTreeModel, _ path: String) -> FileTreeModel.Row? { model.rows.first { $0.path == path } }

    /// Whether the session has a connection (its source), flipped by the test.
    @MainActor private final class Link {
        var isOpen = false
    }

    // MARK: Tree

    @Test func foldersStartCollapsedAndExpandOnToggle() async {
        let rig = await rig()
        let saved = Log<FilesViewState>()
        let model = FileTreeModel(files: rig.files, onStateChange: { saved.record($0) })
        await model.start()
        #expect(model.rows.map(\.path) == ["Sources", "build", "README.md"])
        #expect(row(model, "build")?.ignored == true)
        #expect(model.rows.allSatisfy { !$0.isExpanded })

        await model.toggle("Sources")
        #expect(model.rows.map(\.path) == ["Sources", "Sources/App", "Sources/main.swift", "build", "README.md"])
        #expect(row(model, "Sources/main.swift")?.depth == 1)
        #expect(row(model, "Sources")?.isExpanded == true)
        #expect(saved.items.last == FilesViewState(expanded: ["Sources"]))

        await model.toggle("Sources")
        #expect(model.rows.map(\.path) == ["Sources", "build", "README.md"])
        #expect(saved.items.last == FilesViewState())
        await rig.end()
    }

    @Test func anExpandedFolderShowsLoadingUntilItsListingArrives() async {
        let rig = await rig()
        let model = FileTreeModel(files: rig.files)
        await model.start()
        rig.source.holdList("Sources")
        let toggling = Task { await model.toggle("Sources") }
        await waitUntil { rig.source.isListHeld }
        #expect(row(model, "Sources")?.isLoading == true)
        rig.source.releaseList("Sources")
        await toggling.value
        #expect(row(model, "Sources")?.isLoading == false)
        await rig.end()
    }

    @Test func restoredStateReloadsParentsFirstDropsWhatIsGoneAndPreviewsTheSelection() async {
        let rig = await rig()
        let saved = Log<FilesViewState>()
        let state = FilesViewState(expanded: ["Sources", "Sources/App", "Gone"], selected: "Sources/main.swift")
        let model = FileTreeModel(files: rig.files, state: state, onStateChange: { saved.record($0) })
        await model.start()
        #expect(model.expanded == ["Sources", "Sources/App"])
        #expect(saved.items.last == FilesViewState(expanded: ["Sources", "Sources/App"], selected: "Sources/main.swift"))
        #expect(model.rows.map(\.path).contains("Sources/App/App.swift"))
        #expect(model.preview == .content(path: "Sources/main.swift", Self.main))
        // Parents first; a folder missing from its parent's listing is never asked for.
        #expect(rig.source.listCalls == ["", "Sources", "Sources/App"])
        await rig.end()
    }

    @Test func aRestoredFolderTheDaemonFindsGoneIsDropped() async {
        // The root still lists `Stale`, but listing it answers `notFound` (gone since).
        var tree = Self.tree
        tree[""] = [Self.dir("Sources"), Self.dir("Stale"), Self.dir("build", ignored: true), Self.file("README.md")]
        let rig = await rig(tree: tree)
        let saved = Log<FilesViewState>()
        let model = FileTreeModel(files: rig.files, state: FilesViewState(expanded: ["Sources", "Stale"]), onStateChange: { saved.record($0) })
        await model.start()
        await waitUntil { model.expanded == ["Sources"] }
        #expect(model.expanded == ["Sources"])
        #expect(saved.items.last == FilesViewState(expanded: ["Sources"]))
        await rig.end()
    }

    @Test func aRestoredFolderUnderACollapsedOneLoadsWhenItsParentOpens() async {
        let rig = await rig()
        let model = FileTreeModel(files: rig.files, state: FilesViewState(expanded: ["Sources/App"]))
        await model.start()
        #expect(model.rows.map(\.path) == ["Sources", "build", "README.md"])
        #expect(!rig.source.listCalls.contains("Sources/App"))
        #expect(model.expanded == ["Sources/App"])

        await model.toggle("Sources")
        #expect(model.rows.map(\.path) == ["Sources", "Sources/App", "Sources/App/App.swift", "Sources/main.swift", "build", "README.md"])
        await rig.end()
    }

    @Test func aVanishedExpandedFolderDropsOutAndItsSelectionShowsRemoved() async {
        let rig = await rig()
        let saved = Log<FilesViewState>()
        let model = FileTreeModel(files: rig.files, onStateChange: { saved.record($0) })
        await model.start()
        await model.toggle("Sources")
        await model.toggle("Sources/App")
        rig.source.setContent(.text("app\n", truncated: false, size: 4), for: "Sources/App/App.swift")
        await model.select("Sources/App/App.swift")
        rig.source.setTree(["": [Self.dir("build", ignored: true), Self.file("README.md")], "build": []])
        rig.changed([""])
        await waitUntil { model.expanded.isEmpty }
        #expect(model.rows.map(\.path) == ["build", "README.md"])
        #expect(model.preview == .removed(path: "Sources/App/App.swift"))
        #expect(model.selection == "Sources/App/App.swift")
        #expect(saved.items.last == FilesViewState(selected: "Sources/App/App.swift"))
        await rig.end()
    }

    @Test func aFolderThatCantBeListedShowsItsFailureAndRetries() async {
        let rig = await rig()
        rig.source.failList("build", with: ProtocolError(code: .permissionDenied, message: "Percolator can't read build."))
        let model = FileTreeModel(files: rig.files)
        await model.start()
        await model.toggle("build")
        #expect(row(model, "build")?.failure == "Percolator can't read build.")
        #expect(row(model, "build")?.isLoading == false)
        rig.source.failList("build", with: nil)
        await model.retry("build")
        #expect(row(model, "build")?.failure == nil)
        await rig.end()
    }

    @Test func aFailedReListKeepsTheChildrenAndShowsTheFailureUntilARetryWorks() async {
        let rig = await rig()
        let model = FileTreeModel(files: rig.files)
        await model.start()
        await model.toggle("Sources")
        rig.source.failList("Sources", with: ProtocolError(code: .internalError, message: "Reading the workspace took too long. Try again."))
        rig.changed(["Sources"])
        await waitUntil { row(model, "Sources")?.failure != nil }
        #expect(row(model, "Sources")?.failure == "Reading the workspace took too long. Try again.")
        #expect(model.rows.map(\.path).contains("Sources/main.swift"))

        rig.source.failList("Sources", with: nil)
        await model.retry("Sources")
        #expect(row(model, "Sources")?.failure == nil)
        await rig.end()
    }

    @Test func aRootThatCantBeListedReportsItsFailure() async {
        let rig = await rig()
        let model = FileTreeModel(files: rig.files)
        await model.start()
        #expect(model.rootFailure == nil)
        rig.source.failList("", with: ProtocolError(code: .permissionDenied, message: "Percolator can't read the folder."))
        rig.changed([""])
        await waitUntil { model.rootFailure != nil }
        #expect(model.rootFailure == "Percolator can't read the folder.")
        rig.source.failList("", with: nil)
        await model.retry("")
        #expect(model.rootFailure == nil)
        await rig.end()
    }

    @Test func theSessionGoingUnavailableResetsTheTreeAndPreview() async {
        let rig = await rig()
        rig.source.enqueue(.failure(ProtocolError(code: .invalidRequest, message: "The session is archived.")))
        let saved = Log<FilesViewState>()
        let model = FileTreeModel(files: rig.files, onStateChange: { saved.record($0) })
        await model.start()
        await model.toggle("Sources")
        await model.select("README.md")
        rig.feed.finish()
        await waitUntil { rig.files.phase == .unavailable("The session is archived.") }
        await waitUntil { model.preview == .none }
        #expect(model.rows.isEmpty)
        #expect(model.preview == .none)
        // The window's state is kept: it is the person's, not the daemon's.
        #expect(saved.items.last == FilesViewState(expanded: ["Sources"], selected: "README.md"))
        await rig.files.stop()
    }

    @Test func aWindowStoppingMidLoadNeverStrandsAnotherWindowWaitingOnIt() async {
        let rig = await rig()
        let first = FileTreeModel(files: rig.files)
        let second = FileTreeModel(files: rig.files)
        await first.start()
        await second.start()
        rig.source.holdList("Sources")
        // The first window's toggle owns the shared load; the second's dedupes against it.
        let owner = Task { await first.toggle("Sources") }
        await waitUntil { rig.source.isListHeld }
        await second.toggle("Sources")
        #expect(row(second, "Sources")?.isLoading == true)
        first.stop()
        owner.cancel()
        rig.source.releaseList("Sources")
        await owner.value
        await waitUntil { row(second, "Sources")?.isLoading == false }
        #expect(second.rows.map(\.path).contains("Sources/main.swift"))
        await rig.end()
    }

    @Test func eachWindowKeepsItsOwnExpansionThroughAVanish() async {
        let rig = await rig()
        let first = FileTreeModel(files: rig.files)
        let second = FileTreeModel(files: rig.files)
        await first.start()
        await second.start()
        await first.toggle("Sources")
        await first.toggle("Sources/App")
        await second.toggle("Sources")
        await second.toggle("build")
        var tree = Self.tree
        tree["Sources"] = [Self.file("main.swift")]
        tree["Sources/App"] = nil
        rig.source.setTree(tree)
        rig.changed(["Sources"])
        await waitUntil { first.expanded == ["Sources"] }
        #expect(first.expanded == ["Sources"])
        #expect(second.expanded == ["Sources", "build"])
        await rig.end()
    }

    // MARK: Preview

    @Test func choosingChangesTheSelectionBeforeItReturns() async {
        let rig = await rig()
        let saved = Log<FilesViewState>()
        let model = FileTreeModel(files: rig.files, onStateChange: { saved.record($0) })
        await model.start()
        model.choose("README.md")
        #expect(model.selection == "README.md")
        #expect(model.preview == .loading(path: "README.md"))
        #expect(saved.items.last == FilesViewState(selected: "README.md"))
        await waitUntil { model.preview == .content(path: "README.md", Self.readme) }
        #expect(model.preview == .content(path: "README.md", Self.readme))

        model.toggleNow("Sources")
        #expect(model.expanded == ["Sources"])
        await waitUntil { row(model, "Sources/main.swift") != nil }
        model.toggleNow("Sources")
        #expect(model.expanded.isEmpty)

        model.chooseResult("Sources/App/App.swift")
        #expect(model.selection == "Sources/App/App.swift")
        #expect(model.expanded == ["Sources", "Sources/App"])
        await waitUntil { row(model, "Sources/App/App.swift") != nil }
        #expect(row(model, "Sources/App/App.swift") != nil)
        await rig.end()
    }

    @Test func selectingAFilePreviewsItAndAFolderIsNeverSelected() async {
        let rig = await rig()
        let saved = Log<FilesViewState>()
        let model = FileTreeModel(files: rig.files, onStateChange: { saved.record($0) })
        await model.start()
        await model.select("Sources")
        #expect(model.selection == nil)
        #expect(model.preview == .none)
        await model.select("README.md")
        #expect(model.preview == .content(path: "README.md", Self.readme))
        #expect(saved.items.last == FilesViewState(selected: "README.md"))
        model.choose("Sources")
        // A folder: selection, persisted state and preview stay the file's; nothing is read again.
        #expect(model.selection == "README.md")
        #expect(saved.items.last == FilesViewState(selected: "README.md"))
        #expect(model.preview == .content(path: "README.md", Self.readme))
        #expect(rig.source.readCalls == ["README.md"])
        await model.select(nil)
        #expect(model.preview == .none)
        #expect(saved.items.last == FilesViewState())
        await rig.end()
    }

    @Test func retryReadsTheSelectedFileAgain() async {
        let rig = await rig()
        rig.source.failRead("README.md", with: ProtocolError(code: .permissionDenied, message: "no"))
        let model = FileTreeModel(files: rig.files)
        await model.start()
        await model.select("README.md")
        #expect(model.preview == .failed(path: "README.md", code: .permissionDenied, message: "no"))
        rig.source.failRead("README.md", with: nil)
        model.retryPreview()
        #expect(model.preview == .loading(path: "README.md"))
        await waitUntil { model.preview == .content(path: "README.md", Self.readme) }
        #expect(model.preview == .content(path: "README.md", Self.readme))
        #expect(model.selection == "README.md")
        await rig.end()
    }

    @Test func aRestoredFolderSelectionIsDropped() async {
        let rig = await rig()
        let saved = Log<FilesViewState>()
        let state = FilesViewState(expanded: ["Sources"], selected: "Sources/App")
        let model = FileTreeModel(files: rig.files, state: state, onStateChange: { saved.record($0) })
        await model.start()
        #expect(model.selection == nil)
        #expect(model.preview == .none)
        #expect(saved.items.last == FilesViewState(expanded: ["Sources"]))
        #expect(rig.source.readCalls.isEmpty)
        await rig.end()
    }

    @Test func aDiffDeletedGhostFileIsSelectedAndPreviewsAsDeleted() async {
        let rig = await rig()
        let model = FileTreeModel(files: rig.files)
        await model.start()
        model.apply(diff: DiffSummary(sessionID: Self.session, revision: 1, base: "HEAD", files: [
            DiffFileSummary(path: "Old.swift", status: .deleted, additions: 0, deletions: 1, hash: "a"),
        ], truncated: false))
        await model.select("Old.swift")
        #expect(model.selection == "Old.swift")
        #expect(model.preview == .deleted(path: "Old.swift"))
        await rig.end()
    }

    @Test func aStaleReadNeverReplacesANewerSelection() async {
        let rig = await rig()
        let model = FileTreeModel(files: rig.files)
        await model.start()
        rig.source.delayRead("README.md", by: .milliseconds(200))
        let first = Task { await model.select("README.md") }
        await waitUntil { model.preview == .loading(path: "README.md") }
        await model.select("Sources/main.swift")
        await first.value
        #expect(model.selection == "Sources/main.swift")
        #expect(model.preview == .content(path: "Sources/main.swift", Self.main))
        await rig.end()
    }

    @Test func aPreviewedFileThatIsGoneShowsRemovedAndComesBackWhenRecreated() async {
        let rig = await rig()
        let model = FileTreeModel(files: rig.files)
        await model.start()
        await model.select("README.md")
        rig.source.setTree(["": [Self.dir("Sources"), Self.dir("build", ignored: true)], "Sources": [], "build": []])
        rig.source.setContent(nil, for: "README.md")
        rig.changed([""])
        await waitUntil { model.preview == .removed(path: "README.md") }
        #expect(model.preview == .removed(path: "README.md"))
        #expect(model.selection == "README.md")

        rig.source.setTree(Self.tree)
        rig.source.setContent(.text("again\n", truncated: false, size: 6), for: "README.md")
        rig.changed([""])
        await waitUntil { model.preview == .content(path: "README.md", .text("again\n", truncated: false, size: 6)) }
        #expect(model.preview == .content(path: "README.md", .text("again\n", truncated: false, size: 6)))
        await rig.end()
    }

    @Test func aFileGoneBetweenListingAndReadShowsRemoved() async {
        let rig = await rig()
        rig.source.setContent(nil, for: "README.md")
        let model = FileTreeModel(files: rig.files)
        await model.start()
        await model.select("README.md")
        #expect(model.preview == .removed(path: "README.md"))
        await rig.end()
    }

    @Test func aChangeInThePreviewedFilesFolderReReadsItQuietlyKeepingTheOldContentMeanwhile() async {
        let rig = await rig()
        let model = FileTreeModel(files: rig.files)
        await model.start()
        await model.select("README.md")
        rig.source.setContent(.text("edited\n", truncated: false, size: 7), for: "README.md")
        rig.source.delayRead("README.md", by: .milliseconds(200))
        rig.changed([""])
        await waitUntil { rig.source.readCalls.count == 2 }
        #expect(model.preview == .content(path: "README.md", Self.readme))
        await waitUntil { model.preview == .content(path: "README.md", .text("edited\n", truncated: false, size: 7)) }
        #expect(model.preview == .content(path: "README.md", .text("edited\n", truncated: false, size: 7)))
        await rig.end()
    }

    @Test func aReadCutByADisconnectShowsNoFailureAndReadsAgainOnTheNextListing() async {
        let rig = await rig()
        let model = FileTreeModel(files: rig.files)
        await model.start()
        await model.toggle("Sources")
        await model.select("README.md")
        rig.source.failRead("README.md", with: ClientError.connectionClosed)
        // A quiet re-read cut by a disconnect keeps the content.
        rig.changed([""])
        await waitUntil { rig.source.readCalls.count == 2 }
        try? await Task.sleep(for: .milliseconds(50))
        #expect(model.preview == .content(path: "README.md", Self.readme))
        // A fresh read cut by one stays loading (never a raw ClientError) until the next listing.
        await model.select("README.md")
        #expect(model.preview == .loading(path: "README.md"))
        rig.source.failRead("README.md", with: nil)
        rig.source.setContent(.text("back\n", truncated: false, size: 5), for: "README.md")
        rig.changed(["Sources"])
        await waitUntil { model.preview == .content(path: "README.md", .text("back\n", truncated: false, size: 5)) }
        #expect(model.preview == .content(path: "README.md", .text("back\n", truncated: false, size: 5)))
        await rig.end()
    }

    @Test func overlappingReadsBothCutByADisconnectDontStrandLoading() async {
        let rig = await rig()
        let model = FileTreeModel(files: rig.files)
        await model.start()
        rig.source.failRead("README.md", with: ClientError.connectionClosed)
        rig.source.delayRead("README.md", by: .milliseconds(100))
        let selecting = Task { await model.select("README.md") }
        await waitUntil { model.preview == .loading(path: "README.md") }
        // The quiet re-read supersedes the first read; both fail.
        rig.changed([""])
        await waitUntil { rig.source.readCalls.count == 2 }
        await selecting.value
        try? await Task.sleep(for: .milliseconds(150))
        #expect(model.preview == .loading(path: "README.md"))
        rig.source.failRead("README.md", with: nil)
        rig.source.delayRead("README.md", by: .zero)
        rig.changed([""])
        await waitUntil { model.preview == .content(path: "README.md", Self.readme) }
        #expect(model.preview == .content(path: "README.md", Self.readme))
        await rig.end()
    }

    @Test func aRestoredSelectionBeforeTheFirstConnectionLoadsOnceConnected() async {
        let source = FakeFilesSource()
        source.setTree(Self.tree)
        source.setContent(Self.main, for: "Sources/main.swift")
        let (events, feed) = AsyncStream.makeStream(of: FilesChanged.self)
        source.enqueue(.stream(events))
        let link = Link()
        let files = FilesSession(session: Self.session, source: { link.isOpen ? source : nil }, sleep: { _ in try await Task.sleep(for: .milliseconds(5)) })
        files.start()
        let model = FileTreeModel(files: files, state: FilesViewState(expanded: ["Sources"], selected: "Sources/main.swift"))
        await model.start()
        #expect(model.preview == .loading(path: "Sources/main.swift"))
        link.isOpen = true
        await waitUntil { model.preview == .content(path: "Sources/main.swift", Self.main) }
        #expect(model.preview == .content(path: "Sources/main.swift", Self.main))
        await waitUntil { model.rows.map(\.path).contains("Sources/main.swift") }
        #expect(model.expanded == ["Sources"])
        feed.finish()
        await files.stop()
    }

    @Test func aChangeInAnotherFolderDoesNotReReadThePreview() async {
        let rig = await rig()
        let model = FileTreeModel(files: rig.files)
        await model.start()
        await model.toggle("Sources")
        await model.select("README.md")
        rig.changed(["Sources"])
        await waitUntil { rig.source.listCalls.filter { $0 == "Sources" }.count == 2 }
        try? await Task.sleep(for: .milliseconds(50))
        #expect(rig.source.readCalls == ["README.md"])
        await rig.end()
    }

    @Test func aReadFailureOtherThanNotFoundKeepsItsCode() async {
        let rig = await rig()
        let model = FileTreeModel(files: rig.files)
        await model.start()
        rig.source.failRead("README.md", with: ProtocolError(code: .outsideWorkspace, message: "README.md is outside the session's folder"))
        await model.select("README.md")
        #expect(model.preview == .failed(path: "README.md", code: .outsideWorkspace, message: "README.md is outside the session's folder"))
        rig.source.failRead("README.md", with: ProtocolError(code: .permissionDenied, message: "Percolator can't read README.md."))
        await model.select("README.md")
        #expect(model.preview == .failed(path: "README.md", code: .permissionDenied, message: "Percolator can't read README.md."))
        await rig.end()
    }

    // MARK: Marks

    @Test func diffMarksAndDeletedGhostRows() async {
        let rig = await rig()
        let model = FileTreeModel(files: rig.files)
        await model.start()
        await model.toggle("Sources")
        model.apply(diff: DiffSummary(sessionID: Self.session, revision: 1, base: "HEAD", files: [
            DiffFileSummary(path: "README.md", status: .modified, additions: 1, deletions: 0, hash: "a"),
            DiffFileSummary(path: "Sources/main.swift", status: .untracked, additions: 1, deletions: 0, hash: "b"),
            DiffFileSummary(path: "Sources/Old.swift", status: .deleted, additions: 0, deletions: 3, hash: "c"),
            DiffFileSummary(path: "Hidden/x.swift", status: .modified, additions: 1, deletions: 0, hash: "d"),
            DiffFileSummary(path: "Sources/App/App.swift", oldPath: "App.swift", status: .renamed, additions: 0, deletions: 0, hash: "e"),
            DiffFileSummary(path: "New.swift", status: .added, additions: 1, deletions: 0, hash: "f"),
        ], truncated: false))
        #expect(row(model, "README.md")?.mark == .modified)
        #expect(row(model, "Sources/main.swift")?.mark == .added)
        #expect(model.marks["Sources/App/App.swift"] == .modified)
        #expect(model.marks["New.swift"] == .added)
        #expect(FileTreeModel.Mark.deleted.rawValue == "D")
        // Files only: no roll-up onto folders.
        #expect(row(model, "Sources")?.mark == nil)
        let ghost = row(model, "Sources/Old.swift")
        #expect(ghost?.isDeleted == true)
        #expect(ghost?.mark == .deleted)
        #expect(ghost?.depth == 1)
        // A ghost shows only in a loaded parent.
        #expect(!model.rows.contains { $0.path.hasPrefix("Hidden") })
        #expect(model.isChanged("README.md"))
        #expect(!model.isChanged("Sources"))

        await model.select("Sources/Old.swift")
        #expect(model.preview == .deleted(path: "Sources/Old.swift"))
        #expect(rig.source.readCalls.isEmpty)
        // The diff no longer has it (committed): just gone.
        model.apply(diff: nil)
        #expect(model.rows.allSatisfy { $0.mark == nil && !$0.isDeleted })
        #expect(model.preview == .removed(path: "Sources/Old.swift"))
        await rig.end()
    }

    @Test func aPreviewedFileDeletedInTheDiffShowsDeleted() async {
        let rig = await rig()
        let model = FileTreeModel(files: rig.files)
        await model.start()
        await model.select("README.md")
        rig.source.setTree(["": [Self.dir("Sources"), Self.dir("build", ignored: true)], "Sources": [], "build": []])
        rig.changed([""])
        await waitUntil { model.preview == .removed(path: "README.md") }
        model.apply(diff: DiffSummary(sessionID: Self.session, revision: 2, base: "HEAD", files: [
            DiffFileSummary(path: "README.md", status: .deleted, additions: 0, deletions: 1, hash: "a"),
        ], truncated: false))
        #expect(model.preview == .deleted(path: "README.md"))
        #expect(row(model, "README.md")?.isDeleted == true)
        await rig.end()
    }

    @Test func aSessionWithoutADiffShowsNoMarks() async {
        let rig = await rig()
        let diffSource = FakeDiffSource()
        diffSource.enqueue(.failure(ProtocolError(code: .notAGitRepo, message: "demo is not a git repository")))
        let diff = DiffSession(session: Self.session, source: { diffSource }, sleep: { _ in try await Task.sleep(for: .milliseconds(5)) })
        diff.start()
        await waitUntil { diff.phase != .loading }
        let model = FileTreeModel(files: rig.files)
        await model.start()
        model.apply(diff: DiffSummary(sessionID: Self.session, revision: 1, base: "HEAD", files: [
            DiffFileSummary(path: "README.md", status: .modified, additions: 1, deletions: 0, hash: "a"),
        ], truncated: false))
        model.apply(diff: diff)
        #expect(diff.phase == .unavailable("demo is not a git repository"))
        #expect(model.marks.isEmpty)
        #expect(model.rows.allSatisfy { $0.mark == nil })
        await diff.stop()
        await rig.end()
    }

    // MARK: Filter

    @Test func theFilterSearchesAfterTheDebounceAndAResultExpandsItsAncestors() async {
        let rig = await rig()
        rig.source.setSearchResult(FileSearchResult(paths: ["Sources/App/App.swift"], truncated: true))
        rig.source.setContent(.text("app\n", truncated: false, size: 4), for: "Sources/App/App.swift")
        let saved = Log<FilesViewState>()
        let model = FileTreeModel(files: rig.files, debounce: .milliseconds(30), onStateChange: { saved.record($0) })
        await model.start()
        model.filter = "a"
        model.filter = "ap"
        model.filter = "app"
        await waitUntil { model.results != nil }
        #expect(rig.source.searchCalls == ["app"])
        // The 500-match cap shows as `truncated`.
        #expect(model.results == FileSearchResult(paths: ["Sources/App/App.swift"], truncated: true))
        #expect(!model.isSearching)

        await model.selectResult("Sources/App/App.swift")
        #expect(model.expanded == ["Sources", "Sources/App"])
        #expect(model.selection == "Sources/App/App.swift")
        #expect(model.preview == .content(path: "Sources/App/App.swift", .text("app\n", truncated: false, size: 4)))
        #expect(model.rows.map(\.path).contains("Sources/App/App.swift"))
        #expect(saved.items.last == FilesViewState(expanded: ["Sources", "Sources/App"], selected: "Sources/App/App.swift"))
        model.filter = "  "
        #expect(model.results == nil)
        #expect(rig.source.searchCalls == ["app"])
        await rig.end()
    }

    @Test func theDefaultDebounceIs250Milliseconds() async {
        let rig = await rig()
        let model = FileTreeModel(files: rig.files)
        await model.start()
        model.filter = "readme"
        try? await Task.sleep(for: .milliseconds(120))
        #expect(rig.source.searchCalls.isEmpty)
        #expect(model.isSearching)
        await waitUntil { model.results != nil }
        #expect(rig.source.searchCalls == ["readme"])
        await rig.end()
    }

    @Test func aStaleSearchAnswerIsDropped() async {
        let rig = await rig()
        rig.source.setSearchResult(FileSearchResult(paths: ["old.txt"], truncated: false), for: "old")
        rig.source.setSearchResult(FileSearchResult(paths: ["new.txt"], truncated: false), for: "new")
        rig.source.delaySearch("old", by: .milliseconds(200))
        let model = FileTreeModel(files: rig.files, debounce: .milliseconds(10))
        await model.start()
        model.filter = "old"
        await waitUntil { rig.source.searchCalls == ["old"] }
        model.filter = "new"
        await waitUntil { model.results != nil }
        #expect(model.results?.paths == ["new.txt"])
        try? await Task.sleep(for: .milliseconds(250))
        #expect(model.results?.paths == ["new.txt"])
        await rig.end()
    }

    @Test func clearingTheFilterDropsASearchInFlight() async {
        let rig = await rig()
        rig.source.delaySearch("x", by: .milliseconds(150))
        let model = FileTreeModel(files: rig.files, debounce: .milliseconds(10))
        await model.start()
        model.filter = "x"
        await waitUntil { rig.source.searchCalls == ["x"] }
        model.filter = ""
        #expect(!model.isSearching)
        try? await Task.sleep(for: .milliseconds(250))
        #expect(model.results == nil)
        await rig.end()
    }

    @Test func aFailedSearchShowsItsMessageUntilTheNextAnswer() async {
        let rig = await rig()
        rig.source.failSearch(with: ProtocolError(code: .internalError, message: "Search took too long."))
        let model = FileTreeModel(files: rig.files, debounce: .milliseconds(10))
        await model.start()
        model.filter = "x"
        await waitUntil { model.searchError != nil }
        #expect(model.searchError == "Search took too long.")
        rig.source.failSearch(with: nil)
        model.filter = "y"
        await waitUntil { model.results != nil }
        #expect(model.searchError == nil)
        model.filter = ""
        #expect(model.searchError == nil)
        await rig.end()
    }

    @Test func aFilterChangedWhileStoppedClearsTheOldResults() async {
        let rig = await rig()
        rig.source.setSearchResult(FileSearchResult(paths: ["README.md"], truncated: false), for: "read")
        let model = FileTreeModel(files: rig.files, debounce: .milliseconds(10))
        await model.start()
        model.filter = "read"
        await waitUntil { model.results != nil }
        model.stop()
        model.filter = "other"
        #expect(model.results == nil)
        #expect(model.searchError == nil)
        #expect(!model.isSearching)
        await rig.end()
    }

    @Test func aSearchInFlightWhenTheSessionGoesUnavailableNeverLands() async {
        let rig = await rig()
        rig.source.enqueue(.failure(ProtocolError(code: .invalidRequest, message: "The session is archived.")))
        rig.source.delaySearch("x", by: .milliseconds(200))
        let model = FileTreeModel(files: rig.files, debounce: .milliseconds(10))
        await model.start()
        model.filter = "x"
        await waitUntil { rig.source.searchCalls == ["x"] }
        rig.feed.finish()
        await waitUntil { rig.files.phase == .unavailable("The session is archived.") }
        await waitUntil { !model.isSearching }
        #expect(!model.isSearching)
        try? await Task.sleep(for: .milliseconds(300))
        #expect(model.results == nil)
        await rig.files.stop()
    }

    @Test func aSearchCutByADisconnectAsksAgainOnTheNextListing() async {
        let rig = await rig()
        rig.source.failSearch(with: ClientError.connectionClosed)
        let model = FileTreeModel(files: rig.files, debounce: .milliseconds(10))
        await model.start()
        model.filter = "x"
        await waitUntil { rig.source.searchCalls == ["x"] }
        try? await Task.sleep(for: .milliseconds(50))
        #expect(model.searchError == nil)
        #expect(model.isSearching)
        rig.source.failSearch(with: nil)
        rig.changed([""])
        await waitUntil { model.results != nil }
        #expect(rig.source.searchCalls == ["x", "x"])
        #expect(!model.isSearching)
        await rig.end()
    }

    // MARK: Stop

    @Test func stopDetachesFromTheSession() async {
        let rig = await rig()
        let model = FileTreeModel(files: rig.files)
        await model.start()
        await model.select("README.md")
        model.stop()
        rig.source.setContent(.text("later\n", truncated: false, size: 6), for: "README.md")
        rig.changed([""])
        try? await Task.sleep(for: .milliseconds(100))
        #expect(rig.source.readCalls == ["README.md"])
        #expect(model.preview == .content(path: "README.md", Self.readme))
        await rig.end()
    }

    @Test func noAnswerLandsAfterStop() async {
        let rig = await rig()
        rig.source.delayRead("README.md", by: .milliseconds(100))
        let model = FileTreeModel(files: rig.files, debounce: .milliseconds(10))
        await model.start()
        let reading = Task { await model.select("README.md") }
        await waitUntil { model.preview == .loading(path: "README.md") }
        model.filter = "x"
        model.stop()
        await reading.value
        try? await Task.sleep(for: .milliseconds(100))
        #expect(model.preview == .loading(path: "README.md"))
        #expect(rig.source.searchCalls.isEmpty)
        #expect(model.results == nil)
        await rig.end()
    }

    // MARK: Broken links, truncated folders

    @Test func aListedSymlinkWhoseReadIsNotFoundShowsABrokenLinkNotARemovedFile() async {
        var tree = Self.tree
        tree[""] = [Self.dir("Sources"), FileEntry(name: "dangling", kind: .symlink), Self.file("README.md")]
        let rig = await rig(tree: tree)
        let model = FileTreeModel(files: rig.files)
        await model.start()
        // No content for `dangling`: the fake answers `notFound`, as the daemon does for ELOOP.
        await model.select("dangling")
        #expect(model.preview == .brokenLink(path: "dangling"))
        // A plain file answering `notFound` is still removed.
        rig.source.setContent(nil, for: "README.md")
        await model.select("README.md")
        #expect(model.preview == .removed(path: "README.md"))
        await rig.end()
    }

    @Test func aTruncatedFolderEndsWithANoteRowThatCantBeSelected() async {
        let rig = await rig()
        let model = FileTreeModel(files: rig.files)
        await model.start()
        await model.toggle("Sources")
        rig.source.setTree(Self.tree, truncated: ["", "Sources"])
        rig.changed(["", "Sources"])
        await waitUntil { rig.files.truncated == ["", "Sources"] }
        let rootNote = FileTreeModel.truncationNotePath("")
        let sourcesNote = FileTreeModel.truncationNotePath("Sources")
        #expect(model.rows.map(\.path) == ["Sources", "Sources/App", "Sources/main.swift", sourcesNote, "build", "README.md", rootNote])
        let note = row(model, sourcesNote)
        #expect(note?.isTruncationNote == true)
        #expect(note?.depth == 1)
        #expect(note?.name == "")
        #expect(model.rows.filter(\.isTruncationNote).count == 2)
        await model.select(sourcesNote)
        #expect(model.selection == nil)
        // Collapsed: its note goes with its entries.
        await model.toggle("Sources")
        #expect(model.rows.map(\.path) == ["Sources", "build", "README.md", rootNote])
        await rig.end()
    }
}
