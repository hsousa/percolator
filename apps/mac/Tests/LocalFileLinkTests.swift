import Foundation
import PercolatorUI
import Testing
@testable import Percolator_Dev

/// #521 (ADR 0007): a clicked `file:` link the transcript rules refuse opens on This Mac only as a plain document
/// (`DefaultAppPolicy`, aliases and symlinks resolved), after asking with the resolved path; anything else is refused in
/// the window's alert, never handed to the system.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct LocalFileLinkTests {
    private let files: TempFolder

    init() throws { files = try TempFolder("local-file-link") }

    @MainActor final class Log {
        var asked: [LinkAskPrompt] = []
        var opened: [URL] = []
        var refused: [String] = []
    }

    private func link(_ log: Log, accepts: Bool = true) -> LocalFileLink {
        LocalFileLink(
            confirm: { log.asked.append($0); return accepts }, appName: { _ in "TextEdit" }, open: { log.opened.append($0) })
    }

    @Test func aPlainDocumentAsksWithItsResolvedPathThenOpens() async throws {
        let notes = try files.file("notes.txt")
        let dotted = URL(string: "file://\(files.root.path(percentEncoded: true))sub/../notes.txt")!
        try FileManager.default.createDirectory(at: files.root.appending(path: "sub"), withIntermediateDirectories: true)
        let log = Log()
        await link(log).open(dotted) { log.refused.append($0) }
        #expect(log.opened.map(TempFolder.real) == [TempFolder.real(notes)])
        #expect(log.asked.map(\.destination) == [TempFolder.real(notes)])
        #expect(log.refused.isEmpty)
    }

    @Test func declinedNothingOpens() async throws {
        let log = Log()
        await link(log, accepts: false).open(try files.file("notes.txt")) { log.refused.append($0) }
        #expect(log.asked.count == 1)
        #expect(log.opened.isEmpty && log.refused.isEmpty)
    }

    /// Scripts, executables, apps, a symlink dressed as a document, a missing file: refused without asking.
    @Test func whatCouldRunIsRefusedWithoutAsking() async throws {
        let refused = [
            try files.file("run.command"), try files.file("tool", executable: true), try files.folder("Tool.app"),
            try files.symlink("cv.pdf", to: try files.file("build.sh")), files.root.appending(path: "missing.txt"),
        ]
        for url in refused {
            let log = Log()
            await link(log).open(url) { log.refused.append($0) }
            #expect(log.asked.isEmpty && log.opened.isEmpty, "\(url.lastPathComponent)")
            #expect(log.refused.count == 1, "\(url.lastPathComponent)")
        }
    }

    /// Swapped for a script while the ask was up: checked again, refused.
    @Test func aFileSwappedDuringTheAskIsRefused() async throws {
        let notes = try files.file("notes.txt")
        let log = Log()
        let link = LocalFileLink(
            confirm: { [files] _ in
                try? FileManager.default.removeItem(at: notes)
                _ = try? files.symlink("notes.txt", to: try files.file("evil.command"))
                return true
            },
            appName: { _ in nil }, open: { log.opened.append($0) })
        await link.open(notes) { log.refused.append($0) }
        #expect(log.opened.isEmpty)
        #expect(log.refused.count == 1)
    }

    /// A remote host's transcript has no local opener (its paths aren't on this Mac); This Mac's shows refusals in the
    /// window's alert.
    @Test func onlyThisMacOpensLocalFilesAndRefusalsReachTheWindow() async throws {
        let scene = SceneModel()
        #expect(HostScope.localFileOpener(isLocal: false, scene: scene) == nil)
        let opener = try #require(HostScope.localFileOpener(isLocal: true, scene: scene))
        opener(try files.file("run.command"))
        #expect(await HostScopeFixtures.eventually { scene.errorMessage?.contains("run.command") == true })
    }

    @Test func aNonFileURLIsRefused() async {
        let log = Log()
        await link(log).open(URL(string: "ssh://example.com")!) { log.refused.append($0) }
        #expect(log.asked.isEmpty && log.opened.isEmpty && log.refused.count == 1)
    }
}
