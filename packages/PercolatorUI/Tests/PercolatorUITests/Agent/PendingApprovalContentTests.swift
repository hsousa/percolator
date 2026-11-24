import Foundation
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

    @Test func aSpawnApprovalQuotesThePromptAndStatesTheBudget() {
        let request = SpawnApprovalRequest(id: "s", sessionID: SessionID(host: HostID(rawValue: "h"), local: "p"), sessionName: "epic",
                                           promptExcerpt: "Fix the bug", workspace: "a new worktree off main",
                                           expiresAt: Date(timeIntervalSince1970: 0))
        let content = PendingApprovalContent.spawn(request, budget: 3)
        #expect(content.eyebrow == "New session · from “epic”")
        #expect(content.question == "Start a new session?")
        #expect(content.meta == "a new worktree off main")
        #expect(content.body == "Fix the bug")
        #expect(content.budgetLine == "Allow lets “epic” start up to 3 sessions without asking again. You can revoke it in the session's settings.")
        #expect(content.denyTitle == "Deny" && content.allowTitle == "Allow")
        #expect(content.cardID == "spawn-approval" && content.allowID == "spawn-approval-allow" && content.denyID == "spawn-approval-deny")
        let one = PendingApprovalContent.spawn(request, budget: 1)
        #expect(one.budgetLine == "Allow lets “epic” start 1 session without asking again. You can revoke it in the session's settings.")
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
