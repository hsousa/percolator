import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// #941: the words and ids of the three approval-style cards.
@Suite(.timeLimit(.minutes(1))) struct PendingApprovalContentTests {
    static func request(tool: String, description: String? = nil) -> PermissionRequest {
        PermissionRequest(id: "r", toolName: tool, toolUseID: "t", input: .object([:]), description: description, questions: nil)
    }

    @Test func aToolApprovalNamesTheToolAndAsksAboutIt() {
        let bash = PendingApprovalContent.tool(Self.request(tool: "Bash", description: "Lists files"), summary: "ls -la")
        #expect(bash.eyebrow == "Bash")
        #expect(bash.question == "Allow this command?")
        #expect(bash.secondary == "Lists files")
        #expect(bash.body == "ls -la")
        #expect(bash.denyTitle == "Deny" && bash.allowTitle == "Allow")
        #expect(bash.allowID == "approval-allow" && bash.denyID == "approval-deny")
        #expect(PendingApprovalContent.tool(Self.request(tool: "Edit"), summary: "x").question == "Allow this edit?")
        #expect(PendingApprovalContent.tool(Self.request(tool: "mcp__x__y"), summary: "x").question == "Allow this tool call?")
    }

    @MainActor @Test func aSpawnPlanListsItsSessionsAndSaysWhatAllowCovers() {
        let model = SpawnApprovalModel(pending: SpawnApprovalModelTests.pending(), hostName: nil) { _, _ in }
        let content = PendingApprovalContent.spawn(model)
        #expect(content.eyebrow == "New sessions · from “epic”")
        #expect(content.question == "Start 2 sessions?")
        #expect(content.meta == "As described by the agent: work the epic · In parallel")
        #expect(content.body == "• #0\n   part 0\n• #1 (project root · codex · m)\n   part 1")
        #expect(content.footnote == "Allow covers exactly these 2 sessions; anything else the agent wants asks you again.")
        #expect(content.denyTitle == "Deny" && content.allowTitle == "Allow 2")
        #expect(content.cardID == "spawn-approval" && content.allowID == "spawn-approval-allow" && content.denyID == "spawn-approval-deny")
        let one = PendingApprovalContent.spawn(SpawnApprovalModel(pending: SpawnApprovalModelTests.pending(items: 1, summary: ""), hostName: nil) { _, _ in })
        #expect(one.meta == nil && one.allowTitle == "Allow")
        #expect(one.footnote == "Allow starts this session only; anything else the agent wants asks you again.")
    }

    @Test func aHeldMessageAsksToReleaseIt() {
        let message = HeldSessionMessage(id: "m", from: SessionID(host: HostID(rawValue: "h"), local: "p"), fromName: "epic",
                                         to: SessionID(host: HostID(rawValue: "h"), local: "c"), toName: "fix", excerpt: "hello",
                                         reason: "Hop limit reached")
        let content = PendingApprovalContent.held(message)
        #expect(content.eyebrow == "Held message")
        #expect(content.question == "“epic” → “fix”: release this message?")
        #expect(content.secondary == "Hop limit reached")
        #expect(content.body == "hello")
        #expect(content.denyTitle == "Drop" && content.allowTitle == "Release")
        #expect(content.cardID == "held-message" && content.allowID == "held-message-release" && content.denyID == "held-message-drop")
    }
}
