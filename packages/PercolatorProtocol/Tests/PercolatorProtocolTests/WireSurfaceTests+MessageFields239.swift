import Foundation

/// Version 239's message field pins (#1598): 238's plus how a project's work lands.
extension WireSurfaceTests {
    static let messageFieldSurfaces239: [String: [String]] = messageFieldSurfaces238.merging([
        "MergeQueueCommands": ["landed", "method", "updatesProjectFolder", "verify", "when"],
        "MergeQueueConsentRequest": ["asksMethod", "destination", "id", "isConfigured", "landed", "replaces", "requestedAt", "sessionID", "verify"],
        "MergeQueueConsentAnswerParams": ["allow", "landed", "method", "projectID", "requestID", "shares", "verify"],
    ]) { $1 }
}
