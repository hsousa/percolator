import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// How My issues says a picture is fetched (#1663): gh's login for GitHub's own attachments, and for nothing else.
@Suite(.timeLimit(.minutes(1))) struct MyIssuesImageTests {
    private static let attachment = "https://github.com/user-attachments/assets/0a1b2c3d"
    private static let login: [(prefix: [String], answer: GhAnswer)] = [(["auth", "token"], .json("gho_secret\n"))]

    private func answer(_ url: String, _ gh: FakeCommands) throws -> PanelImageAnswer {
        let input = PrintedTree.input(event: .object(["kind": .string("image"), "url": .string(url)]))
        return try PanelImageAnswer(printed: JSONEncoder().encode(MyIssuesPanelTests().render(input, gh)), panelAPI: 1)
    }

    @Test func anAttachmentIsAskedForWithTheLogin() throws {
        let gh = FakeCommands(Self.login)
        #expect(try answer(Self.attachment, gh) == PanelImageAnswer(headers: ["Authorization": "token gho_secret"]))
        #expect(gh.calls == [["auth", "token", "--hostname", "github.com"]])
    }

    @Test(arguments: [
        "https://images.example/a.png", "https://github.com.evil.example/user-attachments/assets/a", "https://github.com/me/app/raw/a.png",
        "https://evil.example/https://github.com/user-attachments/assets/a", "http://github.com/user-attachments/assets/a",
    ])
    func anyOtherAddressNeverGetsTheLogin(url: String) throws {
        let gh = FakeCommands(Self.login)
        #expect(try answer(url, gh) == PanelImageAnswer())
        #expect(gh.calls.isEmpty)
    }

    @Test(arguments: [GhAnswer.missing, .signedOut, .json("\n")]) func withoutALoginTheAddressIsTriedAsWritten(gh: GhAnswer) throws {
        #expect(try answer(Self.attachment, FakeCommands([(["auth", "token"], gh)])) == PanelImageAnswer())
    }

    @Test func thePanelDeclaresIt() throws {
        let data = try Data(contentsOf: BundledPanels.sourceTree.appending(path: "my-issues/panel.json"))
        #expect(try PanelManifest.parse(data).images)
    }
}
