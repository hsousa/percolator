import Foundation
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorUI

/// "Save a Copy…" (#1175): the workspace folder browser, the name rules, the replace confirmation.
@MainActor @Suite(.timeLimit(.minutes(1))) struct SaveCopyModelTests {
    /// A workspace: folder path -> its entries.
    private nonisolated static let tree: [String: [FileEntry]] = [
        "": [
            FileEntry(name: "docs", kind: .dir), FileEntry(name: "link", kind: .symlink), FileEntry(name: "a.txt", kind: .file),
            FileEntry(name: "build", kind: .dir, ignored: true),
        ],
        "docs": [FileEntry(name: "guides", kind: .dir), FileEntry(name: "b.md", kind: .file)],
        "docs/guides": [],
    ]

    private final class Calls: Sendable {
        let lists = Mutex<[String]>([])
        let saves = Mutex<[(String, Bool)]>([])
        let refusals = Mutex<[ProtocolError]>([])
    }

    private func model(source: String, calls: Calls = Calls()) -> SaveCopyModel {
        SaveCopyModel(
            sourcePath: source,
            list: { folder in
                calls.lists.withLock { $0.append(folder) }
                guard let entries = Self.tree[folder] else { throw ProtocolError(code: .notFound, message: "No such folder \(folder)") }
                return FileListing(entries: entries)
            },
            save: { path, replace in
                calls.saves.withLock { $0.append((path, replace)) }
                if let refusal = calls.refusals.withLock({ $0.isEmpty ? nil : $0.removeFirst() }) { throw refusal }
            }
        )
    }

    @Test func startsBesideAWorkspaceFileWithACopyNameAndListsOnlyFolders() async {
        let copy = model(source: "docs/b.md")
        #expect(copy.name == "b copy.md")
        await copy.load()
        #expect(copy.folder == "docs")
        #expect(copy.folders == ["guides"])
        #expect(copy.breadcrumbs.map(\.path) == ["", "docs"])
        #expect(copy.destination == "docs/b copy.md")
    }

    @Test func aFileOutsideTheWorkspaceStartsAtTheRootAndHiddenFoldersShow() async {
        let copy = model(source: "/etc/hosts")
        #expect(copy.name == "hosts copy")
        await copy.load()
        #expect(copy.folder == "")
        // Symlinks are never folders here (a copy never goes through one); ignored folders still show.
        #expect(copy.folders == ["build", "docs"])
        #expect(copy.destination == "hosts copy")
    }

    @Test func aStartFolderThatIsGoneFallsBackToTheRoot() async {
        let calls = Calls()
        let copy = model(source: "gone/c.txt", calls: calls)
        await copy.load()
        #expect(copy.folder == "")
        #expect(copy.folders == ["build", "docs"])
        #expect(calls.lists.withLock { $0 } == ["gone", ""])
    }

    @Test func navigatesIntoUpAndToABreadcrumb() async {
        let copy = model(source: "a.txt")
        await copy.load()
        await copy.open("docs")
        await copy.open("guides")
        #expect(copy.folder == "docs/guides")
        #expect(copy.folders.isEmpty)
        await copy.up()
        #expect(copy.folder == "docs")
        await copy.go(to: "")
        #expect(copy.folder == "")
        await copy.up()
        #expect(copy.folder == "")
    }

    @Test func aFailedListingSaysWhyAndKeepsTheFolder() async {
        let copy = model(source: "a.txt")
        await copy.load()
        await copy.open("nowhere")
        #expect(copy.folder == "nowhere")
        #expect(copy.listingError == "No such folder nowhere")
        #expect(!copy.canSave)
    }

    @Test func badNamesCantBeSaved() async {
        let copy = model(source: "a.txt")
        await copy.load()
        for bad in ["", "   ", ".", "..", "a/b", "a\0b"] {
            copy.name = bad
            #expect(!copy.canSave, "\(bad)")
            #expect(copy.nameProblem != nil || bad.trimmingCharacters(in: .whitespaces).isEmpty, "\(bad)")
        }
        copy.name = " ok.txt "
        #expect(copy.canSave)
        #expect(copy.destination == "ok.txt")
    }

    @Test func savingReturnsTheCopysPath() async {
        let calls = Calls()
        let copy = model(source: "a.txt", calls: calls)
        await copy.load()
        await copy.open("docs")
        #expect(await copy.submit() == "docs/a copy.txt")
        #expect(calls.saves.withLock { $0.map(\.0) } == ["docs/a copy.txt"])
        #expect(calls.saves.withLock { $0.map(\.1) } == [false])
    }

    @Test func anExistingNameAsksToReplaceAndReplacingSendsReplace() async {
        let calls = Calls()
        calls.refusals.withLock { $0 = [ProtocolError(code: .fileExists, message: "a copy.txt already exists")] }
        let copy = model(source: "a.txt", calls: calls)
        await copy.load()
        #expect(await copy.submit() == nil)
        #expect(copy.phase == .confirmReplace)
        copy.cancelReplace()
        #expect(copy.phase == .editing)
        calls.refusals.withLock { $0 = [ProtocolError(code: .fileExists, message: "a copy.txt already exists")] }
        #expect(await copy.submit() == nil)
        #expect(await copy.confirmReplace() == "a copy.txt")
        #expect(calls.saves.withLock { $0.map(\.1) } == [false, false, true])
    }

    @Test func crumbsAreKeyedByPathAndAnErrorWithoutAMessageReadsTheGenericWording() async {
        let copy = model(source: "docs/b.md")
        await copy.load()
        #expect(copy.breadcrumbs.map(\.id) == ["", "docs"])
        #expect(copy.breadcrumbs.first?.name == "Workspace")
        let failing = SaveCopyModel(sourcePath: "a.txt", list: { _ in throw CancellationError() }, save: { _, _ in
            throw ProtocolError(code: .permissionDenied, message: "")
        })
        await failing.load()
        #expect(failing.listingError == ErrorMessage.text(for: CancellationError()))
        failing.name = "x.txt"
        #expect(await failing.submit() == nil)
        #expect(failing.phase == .failed(ErrorMessage.text(for: ProtocolError(code: .permissionDenied, message: ""))))
    }

    /// The sheet shown again (another window sheet took its place a while) keeps the folder the person browsed to.
    @Test func loadingAgainKeepsTheBrowsedFolder() async {
        let calls = Calls()
        let copy = model(source: "a.txt", calls: calls)
        await copy.load()
        await copy.open("docs")
        await copy.load()
        #expect(copy.folder == "docs")
        #expect(calls.lists.withLock { $0 } == ["", "docs"])
    }

    @Test func aPastedNewlineIsTrimmed() async {
        let copy = model(source: "a.txt")
        await copy.load()
        copy.name = "notes.txt\n"
        #expect(copy.destination == "notes.txt")
        copy.name = "\n"
        #expect(!copy.canSave)
    }

    /// Cancel can't leave a save running: it is off while one is under way.
    @Test func cancelIsOffWhileSaving() async {
        let gate = AsyncStream.makeStream(of: Void.self)
        let copy = SaveCopyModel(sourcePath: "a.txt", list: { _ in FileListing(entries: []) }, save: { _, _ in
            for await _ in gate.stream { break }
        })
        await copy.load()
        #expect(copy.canCancel)
        let saving = Task { await copy.submit() }
        #expect(await waitFor { copy.phase == .saving })
        #expect(!copy.canCancel)
        gate.continuation.yield()
        #expect(await saving.value == "a copy.txt")
        #expect(copy.canCancel)
    }

    @Test func anotherRefusalShowsItsMessageAndEditingClearsIt() async {
        let calls = Calls()
        calls.refusals.withLock { $0 = [ProtocolError(code: .permissionDenied, message: "Percolator can't write a copy.txt.")] }
        let copy = model(source: "a.txt", calls: calls)
        await copy.load()
        #expect(await copy.submit() == nil)
        #expect(copy.phase == .failed("Percolator can't write a copy.txt."))
        copy.name = "b.txt"
        #expect(copy.phase == .editing)
    }
}
