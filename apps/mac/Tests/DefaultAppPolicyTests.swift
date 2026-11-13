import Foundation
import Testing
@testable import Percolator_Dev

/// #522 (ADR 0007): Open in Default App hands over only plain documents, after resolving symlinks and Finder aliases.
@Suite(.timeLimit(.minutes(1))) struct DefaultAppPolicyTests {
    private let files: TempFolder

    init() throws { files = try TempFolder("default-app") }

    private func target(_ url: URL) -> String? { DefaultAppPolicy.target(for: url).map(TempFolder.real) }

    @Test(arguments: [
        "notes.md", "README.txt", "data.csv", "app.log", "config.json", "ci.yaml", "Main.swift", "letter.rtf", "cv.pdf",
        "shot.png", "photo.HEIC", "clip.mp4", "song.mp3", "report.docx", "sheet.xlsx", "deck.pptx", "book.epub",
    ])
    func aPlainDocumentOpens(_ name: String) throws {
        let url = try files.file(name)
        #expect(target(url) == TempFolder.real(url))
    }

    @Test(arguments: [
        "run.py", "build.sh", "build.command", "tool.rb", "x.js", "x.scpt", "x.applescript", "x.fileloc", "x.webloc",
        "x.inetloc", "x.url", "x.jar", "x.dmg", "x.pkg", "x.mobileconfig", "x.terminal", "x.html", "x.svg", "x.xml",
        "x.webarchive", "x.plist", "Makefile", "x.docm", "x.xlsm", "x.pptm", "x.xlsb", "old.doc", "old.xls", "old.ppt",
    ])
    func aFileThatCouldRunIsRefused(_ name: String) throws {
        #expect(DefaultAppPolicy.target(for: try files.file(name)) == nil)
    }

    @Test func anExecutableBitRefusesEvenADocument() throws {
        #expect(DefaultAppPolicy.target(for: try files.file("tool", executable: true)) == nil)
        #expect(DefaultAppPolicy.target(for: try files.file("notes.md", executable: true)) == nil)
    }

    @Test func foldersAndBundlesAreRefused() throws {
        #expect(DefaultAppPolicy.target(for: try files.folder("docs")) == nil)
        #expect(DefaultAppPolicy.target(for: try files.folder("Tool.app")) == nil)
        #expect(DefaultAppPolicy.target(for: try files.folder("Report.pages")) == nil)
    }

    @Test func aSymlinkIsJudgedByWhatItPointsTo() throws {
        #expect(DefaultAppPolicy.target(for: try files.symlink("innocent.md", to: try files.folder("Tool.app"))) == nil)
        #expect(DefaultAppPolicy.target(for: try files.symlink("cv-link.pdf", to: try files.file("run.command"))) == nil)
        let pdf = try files.file("cv.pdf")
        let chain = try files.symlink("two", to: try files.symlink("one", to: pdf))
        #expect(target(chain) == TempFolder.real(pdf))
    }

    /// A symlinked folder in the middle of the path, and `..` after it, resolve on disk (as the daemon reads the path).
    @Test func linksInsideThePathAndDotDotResolvePhysically() throws {
        let real = try files.file("elsewhere/sub/cv.pdf")
        _ = try files.file("elsewhere/cv.pdf", executable: true)
        let linked = try files.symlink("linkdir", to: files.root.appending(path: "elsewhere/sub"))
        #expect(target(linked.appending(path: "cv.pdf")) == TempFolder.real(real))
        // Textually `<root>/cv.pdf` (a plain document), physically `elsewhere/cv.pdf` (executable).
        _ = try files.file("cv.pdf")
        let dotDot = URL(filePath: TempFolder.path(linked) + "/../cv.pdf")
        #expect(DefaultAppPolicy.target(for: dotDot) == nil)
        let dotDotDoc = URL(filePath: TempFolder.path(linked) + "/../sub/cv.pdf")
        #expect(target(dotDotDoc) == TempFolder.real(real))
    }

    @Test func anAliasIsJudgedByWhatItPointsTo() throws {
        #expect(DefaultAppPolicy.target(for: try files.alias("notes.md", to: try files.file("build.command"))) == nil)
        #expect(DefaultAppPolicy.target(for: try files.alias("app-alias", to: try files.folder("Tool.app"))) == nil)
        let pdf = try files.file("cv.pdf")
        #expect(target(try files.alias("cv alias", to: pdf)) == TempFolder.real(pdf))
        // A symlink to an alias to a script.
        let aliased = try files.alias("doc alias", to: try files.file("run.py"))
        #expect(DefaultAppPolicy.target(for: try files.symlink("doc.md", to: aliased)) == nil)
    }

    @Test func aDanglingOrLoopingLinkOrAMissingFileIsRefused() throws {
        #expect(DefaultAppPolicy.target(for: try files.symlink("gone.md", to: files.root.appending(path: "nothing.md"))) == nil)
        _ = try files.symlink("a.md", to: files.root.appending(path: "b.md"))
        #expect(DefaultAppPolicy.target(for: try files.symlink("b.md", to: files.root.appending(path: "a.md"))) == nil)
        #expect(DefaultAppPolicy.target(for: files.root.appending(path: "missing.pdf")) == nil)
    }

    @Test func theAsyncCheckAgreesWithTheRule() async throws {
        let pdf = try files.file("cv.pdf")
        #expect(await DefaultAppPolicy.check(pdf).map(TempFolder.real) == TempFolder.real(pdf))
        #expect(await DefaultAppPolicy.check(try files.file("run.py")) == nil)
        #expect(await DefaultAppPolicy.check(pdf) { _ in "com.apple.installer" } == nil)
    }

    /// #569: a plain document whose default app runs, installs or imports it is refused.
    @Test(arguments: DefaultAppPolicy.deniedHandlers.sorted())
    func aDocumentWhoseDefaultAppRunsItIsRefused(_ handler: String) throws {
        for name in ["notes.txt", "build.log", "cv.pdf"] {
            #expect(DefaultAppPolicy.target(for: try files.file(name)) { _ in handler } == nil)
        }
    }

    @Test func theHandlerIsAskedForTheResolvedFile() throws {
        let pdf = try files.file("cv.pdf")
        let link = try files.symlink("cv-link.pdf", to: pdf)
        var asked: [String] = []
        _ = DefaultAppPolicy.target(for: link) { asked.append(TempFolder.real($0)); return nil }
        #expect(asked == [TempFolder.real(pdf)])
    }

    @Test(arguments: ["com.apple.Preview", "com.apple.TextEdit", nil] as [String?])
    func anOrdinaryOrMissingDefaultAppKeepsTheDocument(_ handler: String?) throws {
        let txt = try files.file("notes.txt")
        #expect(DefaultAppPolicy.target(for: txt) { _ in handler }.map(TempFolder.real) == TempFolder.real(txt))
    }

    /// #569: control characters (NUL, newline, DEL…) refuse the path before anything resolves it.
    @Test(arguments: ["a\nb.txt", "a\u{1}b.txt", "a\u{7F}b.txt", "a\tb.txt"])
    func aPathWithAControlCharacterIsRefused(_ name: String) throws {
        #expect(DefaultAppPolicy.target(for: try files.file(name)) { _ in nil } == nil)
    }

    /// A NUL ends the C string `realpath` reads: without the check this path would open `notes.txt`.
    @Test func aPathWithANulIsRefused() throws {
        let txt = try files.file("notes.txt")
        #expect(DefaultAppPolicy.target(for: URL(filePath: TempFolder.path(txt) + "\0.command")) { _ in nil } == nil)
    }
}
