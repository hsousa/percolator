import Foundation
@testable import PercolatorProtocol

/// Version 87's message field pins (#488, ADR 0005): 86's plus `Hello.personTicket`, `PersonApprovalRequest` and
/// `PersonApprovalAnswerParams`.
extension WireSurfaceTests {
    static let messageFieldSurfaces87: [String: [String]] = messageFieldSurfaces86.merging([
        "Hello": ["clientKind", "deviceName", "invitation", "personTicket", "protocolVersion", "token", "transport"],
        "PersonApprovalRequest": ["expiresAt", "id", "origin", "provenance", "summary"],
        "PersonApprovalAnswerParams": ["allow", "id"],
    ]) { _, added in added }

    /// The keys of 87's new and changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields87() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        return try [
            "Hello": keys(Hello(
                protocolVersion: 87, clientKind: .mac, transport: "local", deviceName: "d", invitation: InvitationProof(id: "i", proof: "p"), token: "t",
                personTicket: String(repeating: "a", count: PersonTicket.hexLength))),
            "PersonApprovalRequest": keys(PersonApprovalRequest(id: "r", summary: "s", origin: "o", provenance: "p", expiresAt: Date(timeIntervalSince1970: 0))),
            "PersonApprovalAnswerParams": keys(PersonApprovalAnswerParams(id: "r", allow: true)),
        ]
    }
}
