import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorDemo

/// The iOS demo's copy of the shared demo world (#1183) and how `DemoFixtures` turns it into a host's state.
@Suite(.timeLimit(.minutes(1))) struct DemoWorldTests {
    /// `fixtures/demo-world.json` in this checkout.
    private static let sharedFile = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appending(path: "fixtures/demo-world.json")

    private let fixtures = DemoFixtures(host: DemoFixtures.hostID, now: Date(timeIntervalSince1970: 1_000_000))

    @Test func theBundledCopyMatchesTheSharedFile() throws {
        let bundled = try #require(DemoWorld.bundledFile)
        #expect(try Data(contentsOf: bundled) == Data(contentsOf: Self.sharedFile), "copy fixtures/demo-world.json to PercolatorDemo/Resources")
        #expect(DemoWorld.bundled == (try DemoWorld.load(from: Self.sharedFile)))
    }

    @Test func slugsAreLowercaseRunsJoinedByOneDash() {
        #expect(DemoFixtures.slug("Goose Alarm") == "goose-alarm")
        #expect(DemoFixtures.slug("louder-honk") == "louder-honk")
        #expect(DemoFixtures.slug("Definitely Shipping in 2027!") == "definitely-shipping-in-2027")
        #expect(DemoFixtures.slug("  --x  ") == "x")
    }

    /// Ids are slugs: two names must never share one (or be empty).
    @Test func everyNameHasItsOwnSlug() {
        let world = DemoWorld.bundled
        for names in [world.projects.map(\.name), world.projects.flatMap(\.sessions).map(\.name), world.groups.map(\.name)] {
            let slugs = names.map(DemoFixtures.slug)
            #expect(Set(slugs).count == names.count && !slugs.contains(""), "\(names)")
        }
    }

    @Test func everySessionIsShownWithItsWorkspaceAndOrder() throws {
        let sessions = fixtures.sessions()
        #expect(Set(sessions.map(\.id)).count == sessions.count)
        let root = try #require(sessions.first { $0.name == "Goose Alarm" })
        #expect(root.workspace == .root)
        #expect(root.status == .idle && root.unread == false && root.agents.first?.turn == nil)
        let honk = try #require(sessions.first { $0.name == "louder-honk" })
        guard case .worktree(_, let branch, _, _) = honk.workspace else { Issue.record("not a worktree"); return }
        #expect(branch == "louder-honk")
        #expect(sessions.first { $0.name == "apple-watch-flap" }?.unread == true)
        let layout = fixtures.sidebar()
        #expect(layout.sessionOrder[fixtures.projectID("Goose Alarm")] == ["Goose Alarm", "louder-honk", "snooze-shame", "apple-watch-flap"].map(fixtures.sessionID))
        guard case .group(let shipping)? = layout.entries.first else { Issue.record("no group"); return }
        #expect(shipping.projectIDs == [fixtures.projectID("Goose Alarm"), fixtures.projectID("Pigeon Post API")])
    }

    @Test func theMidTurnSessionRunsItsLastBashStep() throws {
        let conversation = fixtures.conversation(for: fixtures.agentID("louder-honk"))
        var uses: [ToolUse] = []
        for case .assistant(let message) in conversation.items {
            for case .toolUse(let use) in message.blocks { uses.append(use) }
        }
        #expect(uses.map(\.name) == ["Read", "Edit", "Bash"])
        #expect(uses.map { conversation.toolResults[$0.id] != nil } == [true, true, false])
        #expect(!conversation.items.contains { if case .turnResult = $0 { true } else { false } })
    }

    @Test func aDoneSessionShowsItsReplyAndAnUnknownAgentNothing() {
        let done = fixtures.conversation(for: fixtures.agentID("Plant Therapist"))
        #expect(done.items.contains { if case .turnResult = $0 { true } else { false } })
        #expect(fixtures.conversation(for: fixtures.agentID("nobody")).items.isEmpty)
        #expect(fixtures.conversation(for: fixtures.agentID("Sock Ledger")).items.isEmpty)
    }

    @Test func theTerminalShowsTheWorldsLinesBehindAPrompt() throws {
        let lines = fixtures.scrollback
        #expect(lines.count == DemoWorld.bundled.terminal.lines.count + 1)
        #expect(lines.contains { $0.contains("swift test --filter HonkEngineTests") && $0.hasPrefix("\u{1B}[1;32mdemo") })
        #expect(lines.contains("Test Suite 'HonkEngineTests' passed.\r\n"))
        #expect(try #require(lines.last).hasSuffix("$ "))
        #expect(fixtures.terminalInfo?.id == fixtures.terminalID("louder-honk"))
    }

    @Test func answersDecideWhatFollows() throws {
        let push = try #require(fixtures.request(forSession: "snooze-shame"))
        #expect(DemoFixtures.aftermath(of: push, .allow).reply.contains("git push origin snooze-shame"))
        #expect(DemoFixtures.aftermath(of: push, .deny(message: nil)).result == nil)
        let question = try #require(fixtures.request(forSession: "pigeon-limits"))
        #expect(DemoFixtures.aftermath(of: question, .deny(message: nil)).reply.contains("open"))
        #expect(DemoFixtures.aftermath(of: question, .answers([QuestionAnswer(question: "q", answer: "Refund")])).result == "Answered: Refund")
    }
}
