import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct ToolTokenRegistryTests {
    static let host = HostID(rawValue: "t")
    static func scope(_ session: String, _ agent: String) -> ToolScope {
        ToolScope(sessionID: SessionID(host: host, local: session), agentID: AgentID(host: host, local: agent))
    }

    @Test func mintedTokensAreDistinctLongAndResolveToTheirScope() async {
        let registry = ToolTokenRegistry()
        let first = Self.scope("s1", "a1"), second = Self.scope("s2", "a2")
        let one = await registry.mint(scope: first)
        let two = await registry.mint(scope: second)
        #expect(one != two)
        #expect(one.count >= 43 && two.count >= 43)
        #expect(!one.contains("+") && !one.contains("/") && !one.contains("="))
        #expect(await registry.scope(for: one) == first)
        #expect(await registry.scope(for: two) == second)
    }

    @Test func unknownEmptyAndPrefixTokensResolveToNothing() async {
        let registry = ToolTokenRegistry()
        let token = await registry.mint(scope: Self.scope("s", "a"))
        #expect(await registry.scope(for: "") == nil)
        #expect(await registry.scope(for: "nope") == nil)
        #expect(await registry.scope(for: String(token.dropLast())) == nil)
        #expect(await registry.scope(for: token + "x") == nil)
    }

    @Test func revokingByAgentSessionOrAllInvalidates() async {
        let registry = ToolTokenRegistry()
        let byAgent = await registry.mint(scope: Self.scope("s1", "a1"))
        let bySession = await registry.mint(scope: Self.scope("s2", "a2"))
        let survivor = await registry.mint(scope: Self.scope("s3", "a3"))
        await registry.revoke(agent: AgentID(host: Self.host, local: "a1"))
        #expect(await registry.scope(for: byAgent) == nil)
        #expect(await registry.scope(for: bySession) != nil)
        await registry.revoke(session: SessionID(host: Self.host, local: "s2"))
        #expect(await registry.scope(for: bySession) == nil)
        #expect(await registry.scope(for: survivor) != nil)
        await registry.revokeAll()
        #expect(await registry.scope(for: survivor) == nil)
    }

    @Test func constantTimeEqualityComparesWholeBuffers() {
        #expect(ToolTokenRegistry.constantTimeEquals([1, 2, 3], [1, 2, 3]))
        #expect(!ToolTokenRegistry.constantTimeEquals([1, 2, 3], [1, 2, 4]))
        #expect(!ToolTokenRegistry.constantTimeEquals([1, 2], [1, 2, 0]))
        #expect(!ToolTokenRegistry.constantTimeEquals([], [0]))
    }
}
