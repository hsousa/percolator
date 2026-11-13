import Foundation
import Testing
@testable import PercolatorUI

/// #521, ADR 0007: the ask before a non-web link shows where it really goes, never text that can pretend otherwise.
@Suite(.timeLimit(.minutes(1))) struct LinkAskPromptTests {
    @Test func aLinkShowsItsDestinationAndTheAppThatOpensIt() {
        let prompt = LinkAskPrompt.link(URL(string: "ssh://root@example.com:22")!, app: "Terminal")
        #expect(prompt.destination == "ssh://root@example.com:22")
        #expect(prompt.detail.contains("Terminal"))
        #expect(!prompt.title.isEmpty)
    }

    @Test func noAppSaysSo() {
        let prompt = LinkAskPrompt.link(URL(string: "x-unknown:thing")!, app: nil)
        #expect(!prompt.detail.isEmpty)
        #expect(prompt.detail != LinkAskPrompt.link(URL(string: "x-unknown:thing")!, app: "Thing").detail)
    }

    /// Right-to-left overrides, zero-width and other invisible or non-ASCII marks are shown percent-encoded; existing
    /// escapes stay as they are (no double encoding).
    @Test func invisibleAndNonASCIIMarksArePercentEncoded() {
        #expect(LinkAskPrompt.shown("smb://nas/\u{202E}fdp.exe") == "smb://nas/%E2%80%AEfdp.exe")
        #expect(LinkAskPrompt.shown("ssh://a\u{200B}b") == "ssh://a%E2%80%8Bb")
        #expect(LinkAskPrompt.shown("x:a b\nc") == "x:a%20b%0Ac")
        #expect(LinkAskPrompt.shown("x:%E2%80%AE") == "x:%E2%80%AE")
        #expect(LinkAskPrompt.shown("smb://nas/café") == "smb://nas/caf%C3%A9")
    }

    @Test func aLinkIsShownEncoded() {
        let url = URL(string: "smb://nas/%E2%80%AEfdp.exe")!
        #expect(LinkAskPrompt.link(url, app: nil).destination == "smb://nas/%E2%80%AEfdp.exe")
    }

    /// A file shows its resolved path, encoded the same way.
    @Test func aFileShowsItsPath() {
        let prompt = LinkAskPrompt.file(URL(filePath: "/Users/me/Docs/\u{202E}fdp.txt"), app: "TextEdit")
        #expect(prompt.destination == "/Users/me/Docs/%E2%80%AEfdp.txt")
        #expect(prompt.detail.contains("TextEdit"))
        #expect(prompt.title != LinkAskPrompt.link(URL(string: "ssh://a")!, app: nil).title)
    }

    @Test func aRefusedFileNamesIt() {
        let text = LinkAskPrompt.refusedFile(URL(filePath: "/Users/me/run.command"))
        #expect(text.contains("run.command"))
    }
}
