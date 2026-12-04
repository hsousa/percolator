import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// The trust review names what it reviews and shows Claude project files as files (#744).
@Suite(.timeLimit(.minutes(1))) struct TrustReviewTextTests {
    static let hash = "sha256:" + String(repeating: "ab", count: 32) + " (600 bytes)"
    static let command = TrustItem(file: ".percolator.json", key: "terminals.build.command", value: "make")
    static let settings = TrustItem(file: ".claude/settings.json", key: "contents", value: hash)
    static let mcp = TrustItem(file: ".mcp.json", key: "contents", value: hash)

    @Test func theSubjectFollowsTheItems() {
        #expect(TrustReviewText.subject(of: [Self.command]) == .commands)
        #expect(TrustReviewText.subject(of: [Self.settings, Self.mcp]) == .files)
        #expect(TrustReviewText.subject(of: [Self.command, Self.mcp]) == .both)
        // A `.percolator.json` key that happens to be called `contents` is still a command.
        #expect(TrustReviewText.subject(of: [TrustItem(file: ".percolator.json", key: "contents", value: "x")]) == .commands)
    }

    @Test func titleButtonAndIntroNameWhatIsReviewed() {
        #expect(TrustReviewText.title(.commands) == "Run this repo's commands?")
        #expect(TrustReviewText.approveButton(.commands) == "Trust These Commands")
        #expect(TrustReviewText.title(.files) == "Use this repo's Claude settings?")
        #expect(TrustReviewText.approveButton(.files) == "Trust These Files")
        #expect(TrustReviewText.title(.both) == "Trust this repo's commands and Claude settings?")
        #expect(TrustReviewText.approveButton(.both) == "Trust Repo")
        #expect(TrustReviewText.intro(.files, state: .changed).hasPrefix("This repo's Claude settings changed since you approved them."))
        // What skipping the files costs, not Percolator's commands (#1271).
        #expect(TrustReviewText.intro(.files, state: .untrusted).contains("CLAUDE.md and slash commands"))
        #expect(!TrustReviewText.intro(.files, state: .untrusted).contains("run the following"))
        #expect(TrustReviewText.intro(.commands, state: .changed).hasPrefix("These commands changed"))
    }

    @Test(arguments: [TrustReviewText.Subject.commands, .files, .both])
    func everySubjectHasItsOwnIntroForEachState(subject: TrustReviewText.Subject) {
        let untrusted = TrustReviewText.intro(subject, state: .untrusted)
        let changed = TrustReviewText.intro(subject, state: .changed)
        #expect(!untrusted.isEmpty && !changed.isEmpty && untrusted != changed)
        #expect(changed.contains("changed since you approved"))
        #expect(TrustReviewText.staleNote(subject).hasSuffix("Review them again.") == (subject == .commands))
    }

    @Test func headersAndButtons() {
        #expect(TrustReviewText.commandsHeader() == "Commands")
        #expect(TrustReviewText.filesHeader() == "Claude files")
        #expect(TrustReviewText.showButton() == "Show File")
        #expect(TrustReviewText.hideButton() == "Hide")
        #expect(TrustReviewText.fileName("other") == "other" && TrustReviewText.fileControls("other").isEmpty)
    }

    @Test func fileRowsSayWhatTheyControlAndWhatNotNowMeans() {
        #expect(TrustReviewText.fileName(".claude/settings.json") == "Claude settings")
        #expect(TrustReviewText.fileName(".mcp.json") == "MCP servers")
        #expect(TrustReviewText.fileControls(".claude/settings.json").contains("Hooks"))
        #expect(TrustReviewText.fileControls(".mcp.json").contains("MCP servers"))
        #expect(TrustReviewText.notNow() == "Not Now: Claude Code runs without this file's settings.")
    }

    @Test func theHashIsSecondaryDetail() {
        #expect(TrustReviewText.fingerprint(Self.settings) == "SHA-256 abababababab · 600 bytes")
        #expect(TrustReviewText.fingerprint(Self.command) == nil)
        #expect(TrustReviewText.fingerprint(TrustItem(file: ".mcp.json", key: "contents", value: "sha256:short (3 bytes)")) == nil)
    }

    @Test(arguments: ["not a regular file", "too large", "unreadable"])
    func anUnhashedFileSaysWhyItCantBeApproved(value: String) throws {
        let reason = try #require(TrustReviewText.unapprovable(TrustItem(file: ".mcp.json", key: "contents", value: value)))
        #expect(reason.contains("can't be approved"))
        #expect(TrustReviewText.fingerprint(TrustItem(file: ".mcp.json", key: "contents", value: value)) == nil)
    }

    @Test func hashedFilesAndCommandsAreApprovable() {
        #expect(TrustReviewText.unapprovable(Self.settings) == nil)
        #expect(TrustReviewText.unapprovable(Self.command) == nil)
    }
}

@Suite(.timeLimit(.minutes(1))) struct TrustFileBodyTests {
    static func file(current: TrustFileVersion, approved: TrustFileVersion?) -> TrustFile {
        TrustFile(file: ".mcp.json", current: current, approved: approved)
    }

    static func text(_ text: String) -> TrustFileVersion { TrustFileVersion(exists: true, text: text) }

    @Test func bothVersionsKnownShowTheChange() {
        let body = TrustFileBody(Self.file(current: Self.text("a\nc"), approved: Self.text("a\nb")))
        #expect(body.content == .diff([
            DiffLine(kind: .context, text: "a"), DiffLine(kind: .removed, text: "b"), DiffLine(kind: .added, text: "c"),
        ]))
        #expect(body.notes.isEmpty)
    }

    @Test func aFileTheApprovalDidntHaveIsAllAdded() {
        let body = TrustFileBody(Self.file(current: Self.text("x"), approved: .absent))
        #expect(body.content == .diff([DiffLine(kind: .added, text: "x")]))
    }

    @Test func noApprovedVersionShowsTheContentsAndSaysWhy() {
        let body = TrustFileBody(Self.file(current: Self.text("x\ny"), approved: nil))
        #expect(body.content == .contents(["x", "y"]))
        #expect(body.notes.count == 1)
        #expect(!body.isDiff)
    }

    @Test func anUnshownApprovedVersionShowsTheContentsWithItsReason() {
        let body = TrustFileBody(Self.file(current: Self.text("x"), approved: TrustFileVersion(exists: true, unshownReason: "It's too large to show.")))
        #expect(body.content == .contents(["x"]))
        #expect(body.notes == ["The approved version isn't shown. It's too large to show."])
    }

    @Test func aDeletedFileShowsWhatWasApprovedAsRemoved() {
        let body = TrustFileBody(Self.file(current: .absent, approved: Self.text("x")))
        #expect(body.content == .diff([DiffLine(kind: .removed, text: "x")]))
        #expect(body.notes.contains("The file was deleted since you approved it."))
    }

    @Test func anUnshownCurrentFileGivesTheDaemonsReason() {
        let body = TrustFileBody(Self.file(current: TrustFileVersion(exists: true, unshownReason: "It isn't text."), approved: Self.text("x")))
        #expect(body.content == .unshown("It isn't text."))
    }

    @Test func aMissingFileWithNothingApprovedSaysSo() {
        #expect(TrustFileBody(Self.file(current: .absent, approved: .absent)).content == .unshown("The file isn't there any more."))
    }

    @Test func hiddenCharactersAreMadeVisibleButTabsStay() {
        let body = TrustFileBody(Self.file(current: Self.text("\t\"cmd\": \"ok\u{202E}lmth.exe\""), approved: nil))
        #expect(body.content == .contents(["\t\"cmd\": \"ok\\u{202E}lmth.exe\""]))
    }

    @Test func windowsLineEndingsArentShownAsEscapes() {
        let body = TrustFileBody(Self.file(current: Self.text("a\r\nc\r\n"), approved: Self.text("a\r\nb\r\n")))
        #expect(body.content == .diff([
            DiffLine(kind: .context, text: "a"), DiffLine(kind: .removed, text: "b"), DiffLine(kind: .added, text: "c"),
            DiffLine(kind: .context, text: ""),
        ]))
    }

    @Test func aLoneCarriageReturnInsideALineStaysVisible() {
        #expect(TrustFileBody(Self.file(current: Self.text("a\rb"), approved: nil)).content == .contents(["a\\u{D}b"]))
    }

    @Test func sidesPastTheLineCapAreShownWithoutADiff() {
        let long = (0..<(TrustFileBody.maxLines + 1)).map(String.init).joined(separator: "\n")
        let body = TrustFileBody(Self.file(current: Self.text(long), approved: Self.text("x")))
        #expect(!body.isDiff)
        #expect(body.notes.contains("It's too long to compare with the approved version."))
    }

    @Test func longFilesAreCutWithANote() {
        let text = (0..<(TrustFileBody.maxLines + 5)).map(String.init).joined(separator: "\n")
        let body = TrustFileBody(Self.file(current: Self.text(text), approved: nil))
        guard case .contents(let lines) = body.content else { Issue.record("not contents"); return }
        #expect(lines.count == TrustFileBody.maxLines)
        // Numbers are formatted for the locale ("2,000"), so only the sentence is pinned.
        #expect(body.notes.last?.hasPrefix("Showing the first ") == true)
        #expect(body.notes.last?.hasSuffix(" lines.") == true)
    }

    static func status(_ state: TrustState, commands: Int, files: [String] = []) -> ProjectTrustStatus {
        let items = (0..<commands).map { TrustItem(file: ".percolator.json", key: "terminals.t\($0).command", value: "make") }
            + files.map { TrustItem(file: $0, key: TrustItem.contentsKey, value: "sha256:x") }
        return ProjectTrustStatus(projectID: ProjectID(host: HostID(rawValue: "h"), local: "p"), state: state, hash: "h", items: items)
    }

    @Test func theBannerCountsCommands() {
        #expect(TrustReviewText.banner(Self.status(.untrusted, commands: 1)) == "This repo wants to run 1 command. It is ignored until you approve it.")
        #expect(TrustReviewText.banner(Self.status(.untrusted, commands: 3)) == "This repo wants to run 3 commands. They are ignored until you approve them.")
        #expect(TrustReviewText.banner(Self.status(.changed, commands: 2)).hasPrefix("This repo's commands changed"))
    }

    /// The banner names what Claude Code loses while its files wait (#1271), not only "commands".
    @Test(arguments: [TrustState.untrusted, .changed])
    func theBannerNamesWhatClaudeLosesWithoutItsFiles(state: TrustState) {
        for text in [
            TrustReviewText.banner(Self.status(state, commands: 0, files: [".claude/settings.json"])),
            TrustReviewText.banner(Self.status(state, commands: 2, files: [".mcp.json"])),
        ] {
            #expect(text.contains("settings, CLAUDE.md and slash commands"))
        }
    }
}
