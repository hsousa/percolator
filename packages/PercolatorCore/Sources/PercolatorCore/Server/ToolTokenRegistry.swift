import Foundation
import PercolatorProtocol
import Security

/// In-memory tool tokens: one minted per agent launch, bound to `(session, agent)`, revoked on agent exit, session
/// removal and daemon stop. Never persisted. `DaemonServer` validates a `.tool` hello against it and re-checks the
/// token on every request and event of that connection, so a revoke takes effect on a live connection.
public actor ToolTokenRegistry {
    private var entries: [(token: [UInt8], scope: ToolScope)] = []

    public init() {}

    /// A fresh 256-bit random token (base64url, no padding: 43 characters) for `scope`.
    public func mint(scope: ToolScope) -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        if SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) != errSecSuccess {
            var generator = SystemRandomNumberGenerator()
            for index in bytes.indices { bytes[index] = generator.next() }
        }
        let token = Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        entries.append((Array(token.utf8), scope))
        return token
    }

    /// The scope `token` was minted for, nil when unknown, empty or revoked. Every entry is compared in full (no early
    /// exit), so timing says nothing about how close a guess was.
    public func scope(for token: String) -> ToolScope? {
        let candidate = Array(token.utf8)
        guard !candidate.isEmpty else { return nil }
        var found: ToolScope?
        for entry in entries where Self.constantTimeEquals(entry.token, candidate) {
            found = entry.scope
        }
        return found
    }

    public func revoke(agent: AgentID) {
        entries.removeAll { $0.scope.agentID == agent }
    }

    /// Revokes one token (its launch ended); unknown tokens are ignored.
    public func revoke(token: String) {
        let candidate = Array(token.utf8)
        entries.removeAll { Self.constantTimeEquals($0.token, candidate) }
    }

    public func revoke(session: SessionID) {
        entries.removeAll { $0.scope.sessionID == session }
    }

    public func revokeAll() {
        entries.removeAll()
    }

    /// Byte equality in time that depends only on the lengths, never on where the first difference is.
    static func constantTimeEquals(_ lhs: [UInt8], _ rhs: [UInt8]) -> Bool {
        var difference = UInt8(lhs.count == rhs.count ? 0 : 1)
        let length = max(lhs.count, rhs.count)
        for index in 0..<length {
            let left = index < lhs.count ? lhs[index] : 0
            let right = index < rhs.count ? rhs[index] : 0
            difference |= left ^ right
        }
        return difference == 0
    }
}
