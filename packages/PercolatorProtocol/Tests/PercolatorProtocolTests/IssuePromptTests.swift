import Foundation
import Testing
@testable import PercolatorProtocol

/// #1617: the prompt a session on an issue starts with, and `sessions.issuePrompt` on the wire (248).
@Suite(.timeLimit(.minutes(1))) struct IssuePromptTests {
    private func item(_ url: String = "https://github.com/acme/widgets/issues/42") throws -> WorkItem {
        try #require(WorkItemRecognizer.item(for: url))
    }

    @Test func theDefaultNamesTheIssueItsTitleAndItsLink() throws {
        let prompt = IssuePrompt.fill(IssuePrompt.defaultTemplate, item: try item(), title: "Crash on launch")
        #expect(prompt == "Work on #42: Crash on launch\nhttps://github.com/acme/widgets/issues/42")
    }

    @Test func everyPlaceholderIsReplacedAndUnknownOnesStay() throws {
        let prompt = IssuePrompt.fill("/ptr:issue {n} {ref} {repo} {title} {url} {n} {other} {N}", item: try item(), title: "T")
        #expect(prompt == "/ptr:issue 42 #42 acme/widgets T https://github.com/acme/widgets/issues/42 42 {other} {N}")
    }

    @Test func aTitleHoldingAPlaceholderStaysAsWritten() throws {
        let prompt = IssuePrompt.fill("{title} | {url}", item: try item(), title: "Escape {url} and {title}")
        #expect(prompt == "Escape {url} and {title} | https://github.com/acme/widgets/issues/42")
    }

    @Test(arguments: [nil, "", "  \n "] as [String?])
    func aMissingTitleTakesItsSeparatorWithIt(_ title: String?) throws {
        let item = try item()
        #expect(IssuePrompt.fill(IssuePrompt.defaultTemplate, item: item, title: title) == "Work on #42\n\(item.url)")
        #expect(IssuePrompt.fill("{ref} - {title}!", item: item, title: title) == "#42!")
        #expect(IssuePrompt.fill("Fix {title} now", item: item, title: title) == "Fix  now")
    }

    @Test(arguments: ["", " \n\t", String(repeating: "x", count: IssuePrompt.maxTemplateBytes + 1)])
    func anUnusableTemplateIsTheDefault(_ template: String) throws {
        #expect(IssuePrompt.template(template) == nil)
        #expect(try IssuePrompt.fill(template, item: item(), title: "T") == IssuePrompt.fill(IssuePrompt.defaultTemplate, item: item(), title: "T"))
    }

    @Test func aTitleIsOneCleanBoundedLine() throws {
        #expect(try IssuePrompt.fill("{title}", item: item(), title: " a\r\nb\u{202E}\u{0}c  d ") == "a b c d")
        #expect(try IssuePrompt.fill("{title}", item: item(), title: String(repeating: "é", count: 1000)).count == IssuePrompt.maxTitleLength)
        #expect(try IssuePrompt.fill("{title}", item: item(), title: "Ship 👩‍💻 mode") == "Ship 👩‍💻 mode")
    }

    @Test func theSettingOnTheWire() throws {
        let key = ProjectSettingKey.issuePrompt
        #expect(key.rawValue == "sessions.issuePrompt" && HostSettingKey.issuePrompt == key.rawValue && key.isGitOnly && !key.isCommand)
        var user = ProjectUserSettings()
        user[key] = .string("x")
        #expect(user.isEmpty && user[key] == nil)
        let decode = { (json: String) in try PercolatorJSON.decoder().decode(HostSettings.self, from: Data(json.utf8)) }
        #expect(try decode(#"{"xcslotShims":true,"issuePrompt":"Fix {ref}"}"#).issuePrompt == "Fix {ref}")
        #expect(try decode(#"{"xcslotShims":true}"#).issuePrompt == nil)
        #expect(try decode(#"{"xcslotShims":true,"issuePrompt":4}"#).issuePrompt == nil)
    }
}
