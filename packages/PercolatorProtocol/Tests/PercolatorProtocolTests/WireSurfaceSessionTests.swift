import Foundation
import Testing
@testable import PercolatorProtocol

/// `AccountUsage`'s pins (moved out of `WireSurfaceTests`' body for its size limit).
extension WireSurfaceTests {
    /// `AccountUsage`'s JSON keys (the `usage` event and Welcome); pinned from version 25, which added it.
    static let accountUsageFieldSurfaces: [Int: [String]] = [
        25: ["fiveHour", "plan", "sevenDay", "updatedAt"],
        26: ["fiveHour", "plan", "sevenDay", "updatedAt"],
        27: ["fiveHour", "plan", "sevenDay", "updatedAt"],
        28: ["fiveHour", "plan", "sevenDay", "updatedAt"],
        29: ["fiveHour", "plan", "sevenDay", "updatedAt"],
        30: ["fiveHour", "plan", "sevenDay", "updatedAt"],
        31: ["fiveHour", "plan", "sevenDay", "updatedAt"],
        32: ["fiveHour", "plan", "sevenDay", "updatedAt"],
        33: ["fiveHour", "plan", "sevenDay", "updatedAt"],
        34: ["fiveHour", "plan", "sevenDay", "updatedAt"],
        35: ["fiveHour", "plan", "sevenDay", "updatedAt"],
        36: ["fiveHour", "plan", "sevenDay", "updatedAt"],
        37: ["fiveHour", "plan", "sevenDay", "updatedAt"],
        38: ["fiveHour", "plan", "sevenDay", "updatedAt"],
        39: ["fiveHour", "plan", "sevenDay", "updatedAt"],
        40: ["fiveHour", "plan", "sevenDay", "updatedAt"],
        41: ["fiveHour", "plan", "sevenDay", "updatedAt"],
        42: ["fiveHour", "plan", "sevenDay", "updatedAt"],
        43: ["fiveHour", "plan", "sevenDay", "updatedAt"],
        44: ["fiveHour", "plan", "sevenDay", "updatedAt"],
        45: ["fiveHour", "plan", "sevenDay", "updatedAt"],
        46: ["fiveHour", "plan", "sevenDay", "updatedAt"],
        47: ["fiveHour", "plan", "sevenDay", "updatedAt"],
        48: ["fiveHour", "plan", "sevenDay", "updatedAt"],
        49: ["fiveHour", "plan", "sevenDay", "updatedAt"],
        50: ["fiveHour", "plan", "sevenDay", "updatedAt"],
        51: ["fiveHour", "plan", "sevenDay", "updatedAt"],
        52: ["fiveHour", "plan", "sevenDay", "updatedAt"],
        53: ["fiveHour", "plan", "sevenDay", "updatedAt"],
        54: ["fiveHour", "plan", "sevenDay", "updatedAt"],
        55: ["fiveHour", "plan", "sevenDay", "updatedAt"],
        56: ["fiveHour", "plan", "sevenDay", "updatedAt"],
        57: ["fiveHour", "plan", "sevenDay", "updatedAt"],
        58: ["fiveHour", "plan", "sevenDay", "updatedAt"],
        59: ["fiveHour", "plan", "sevenDay", "updatedAt"],
        60: ["fiveHour", "plan", "sevenDay", "updatedAt"],
        61: ["fiveHour", "plan", "sevenDay", "updatedAt"],
        62: ["fiveHour", "modelWeekly", "plan", "sevenDay", "updatedAt"],
        63: ["fiveHour", "modelWeekly", "plan", "sevenDay", "updatedAt"],
        64: ["fiveHour", "modelWeekly", "plan", "sevenDay", "updatedAt"],
        65: ["fiveHour", "modelWeekly", "plan", "sevenDay", "updatedAt"],
        66: ["fiveHour", "modelWeekly", "plan", "sevenDay", "updatedAt"],
        67: ["fiveHour", "modelWeekly", "plan", "sevenDay", "updatedAt"],
        68: ["fiveHour", "modelWeekly", "plan", "sevenDay", "updatedAt"],
        69: ["fiveHour", "modelWeekly", "plan", "sevenDay", "updatedAt"],
        70: ["fiveHour", "modelWeekly", "plan", "sevenDay", "updatedAt"],
        71: ["fiveHour", "modelWeekly", "plan", "sevenDay", "updatedAt"],
        72: ["fiveHour", "modelWeekly", "plan", "sevenDay", "updatedAt"],
        73: ["fiveHour", "modelWeekly", "plan", "sevenDay", "updatedAt"],
        74: ["fiveHour", "modelWeekly", "plan", "sevenDay", "updatedAt"],
        75: ["fiveHour", "modelWeekly", "plan", "sevenDay", "updatedAt"],
        76: ["fiveHour", "modelWeekly", "plan", "sevenDay", "updatedAt"],
        77: ["fiveHour", "modelWeekly", "plan", "sevenDay", "updatedAt"],
        78: ["fiveHour", "modelWeekly", "plan", "sevenDay", "updatedAt"],
        79: ["fiveHour", "modelWeekly", "plan", "sevenDay", "updatedAt"],
        80: ["fiveHour", "modelWeekly", "plan", "sevenDay", "updatedAt"],
        81: ["fiveHour", "modelWeekly", "plan", "sevenDay", "updatedAt"],
        82: ["fiveHour", "modelWeekly", "plan", "sevenDay", "updatedAt"],
        83: ["fiveHour", "modelWeekly", "plan", "sevenDay", "updatedAt"],
        84: ["fiveHour", "modelWeekly", "plan", "sevenDay", "updatedAt"],
        85: ["fiveHour", "modelWeekly", "plan", "sevenDay", "updatedAt"],
        86: ["fiveHour", "modelWeekly", "plan", "sevenDay", "updatedAt"],
        87: ["fiveHour", "modelWeekly", "plan", "sevenDay", "updatedAt"],
        88: ["fiveHour", "modelWeekly", "plan", "sevenDay", "updatedAt"],
        89: ["fiveHour", "modelWeekly", "plan", "sevenDay", "updatedAt"],
        90: ["fiveHour", "modelWeekly", "plan", "sevenDay", "updatedAt"],
        91: ["fiveHour", "modelWeekly", "plan", "sevenDay", "updatedAt"],
        92: ["fiveHour", "modelWeekly", "plan", "sevenDay", "updatedAt"],
        93: ["fiveHour", "modelWeekly", "plan", "sevenDay", "updatedAt"],
        94: ["fiveHour", "modelWeekly", "plan", "sevenDay", "updatedAt"],
        95: ["fiveHour", "modelWeekly", "plan", "sevenDay", "updatedAt"],
        96: ["fiveHour", "modelWeekly", "plan", "sevenDay", "updatedAt"],
        97: ["fiveHour", "modelWeekly", "plan", "sevenDay", "updatedAt"],
        98: ["fiveHour", "modelWeekly", "plan", "sevenDay", "updatedAt"],
    ]

    /// `ModelUsageWindow`'s JSON keys; pinned from version 62, which added it.
    static let modelUsageWindowFieldSurfaces: [Int: [String]] = [
        62: ["name", "window"],
        63: ["name", "window"],
        64: ["name", "window"],
        65: ["name", "window"],
        66: ["name", "window"],
        67: ["name", "window"],
        68: ["name", "window"],
        69: ["name", "window"],
        70: ["name", "window"],
        71: ["name", "window"],
        72: ["name", "window"],
        73: ["name", "window"],
        74: ["name", "window"],
        75: ["name", "window"],
        76: ["name", "window"],
        77: ["name", "window"],
        78: ["name", "window"],
        79: ["name", "window"],
        80: ["name", "window"],
        81: ["name", "window"],
        82: ["name", "window"],
        83: ["name", "window"],
        84: ["name", "window"],
        85: ["name", "window"],
        86: ["name", "window"],
        87: ["name", "window"],
        88: ["name", "window"],
        89: ["name", "window"],
        90: ["name", "window"],
        91: ["name", "window"],
        92: ["name", "window"],
        93: ["name", "window"],
        94: ["name", "window"],
        95: ["name", "window"],
        96: ["name", "window"],
        97: ["name", "window"],
        98: ["name", "window"],
    ]

    @Test func currentVersionMatchesItsPinnedModelUsageWindowFields() throws {
        let value = ModelUsageWindow(name: "Sonnet", window: UsageWindow(utilization: 0.1))
        let json = try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any]
        #expect(Self.modelUsageWindowFieldSurfaces[ProtocolVersion.current] == json?.keys.sorted())
    }

    @Test func currentVersionMatchesItsPinnedAccountUsageFields() throws {
        let usage = AccountUsage(
            fiveHour: UsageWindow(utilization: 0.1), sevenDay: UsageWindow(utilization: 0.2), updatedAt: Date(timeIntervalSince1970: 0), plan: "Claude Pro",
            modelWeekly: []
        )
        let json = try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(usage)) as? [String: Any]
        #expect(Self.accountUsageFieldSurfaces[ProtocolVersion.current] == json?.keys.sorted())
    }
}

/// `Agent`'s pins (moved out of `WireSurfaceTests`' body for its size limit).
extension WireSurfaceTests {
    /// `Agent`'s encoded keys with every field set; pinned from version 31.
    static let agentFields: [Int: [String]] = [
        31: ["claudeSessionID", "context", "effective", "id", "lastExit", "limit", "mode", "previousClaudeSessionIDs", "runningTasks", "settings", "turn"],
        32: ["claudeSessionID", "context", "effective", "id", "lastExit", "limit", "mode", "previousClaudeSessionIDs", "runningTasks", "settings", "turn"],
        33: ["claudeSessionID", "context", "effective", "id", "lastExit", "limit", "mode", "previousClaudeSessionIDs", "runningTasks", "settings", "turn"],
        34: ["claudeSessionID", "context", "effective", "id", "lastExit", "limit", "mode", "previousClaudeSessionIDs", "runningTasks", "settings", "turn"],
        35: ["claudeSessionID", "context", "effective", "id", "lastExit", "limit", "mode", "previousClaudeSessionIDs", "runningTasks", "settings", "turn"],
        36: ["claudeSessionID", "context", "effective", "id", "lastExit", "limit", "mode", "previousClaudeSessionIDs", "runningTasks", "settings", "turn"],
        37: ["claudeSessionID", "context", "effective", "id", "lastExit", "limit", "mode", "previousClaudeSessionIDs", "runningTasks", "settings", "turn"],
        38: ["claudeSessionID", "context", "effective", "id", "lastExit", "limit", "mode", "previousClaudeSessionIDs", "runningTasks", "settings", "turn"],
        39: ["context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "previousConversationIDs", "provider", "runningTasks", "settings", "turn"],
        40: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        41: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        42: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        43: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        44: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        45: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        46: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        47: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        48: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        49: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        50: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        51: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        52: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        53: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        54: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        55: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        56: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        57: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        58: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        59: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        60: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        61: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        62: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        63: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        64: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        65: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        66: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        67: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        68: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        69: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        70: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        71: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        72: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        73: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        74: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        75: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        76: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        77: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        78: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        79: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        80: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        81: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        82: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        83: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        84: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        85: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        86: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        87: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        88: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        89: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        90: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        91: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        92: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        93: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        94: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        95: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        96: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        97: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        98: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
    ]

    @Test func currentVersionMatchesItsPinnedAgentFields() throws {
        let agent = Agent(
            id: AgentID(host: HostID(rawValue: "h"), local: "a"), conversationID: "c", previousConversationIDs: ["p"],
            lastExit: AgentExit(reason: .crashed, message: "m", at: Date(timeIntervalSince1970: 0)), mode: .terminal, turn: .running,
            limit: AgentLimit(kind: .session), settings: AgentSettings(model: "m"), effective: AgentSettings(model: "m"),
            context: ContextUsage(usedTokens: 1), runningTasks: 1, provider: .claude,
            turnStartedAt: Date(timeIntervalSince1970: 0), pendingRequest: PendingRequestSummary(requestID: "r", kind: .approval, tool: "Bash")
        )
        let json = try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(agent)) as? [String: Any]
        #expect(Self.agentFields[ProtocolVersion.current] == json?.keys.sorted())
    }
}

/// The prompt-first session pins (#209).
extension WireSurfaceTests {
    /// The prompt-first session (#209) messages' encoded keys with every field set, and `WorkspaceRequest.existingBranch`'s
    /// encoding; pinned from version 37, which added them (`SetAccountParams` from 41, which added `restart`).
    static let promptFirstFieldSurfaces: [Int: [String: [String]]] = [
        37: [
            "Session": [
                "accountID", "agents", "createdAt", "id", "lastActivityAt", "layout", "name", "namePending", "projectID", "status",
                "terminals", "unread", "workspace",
            ],
            "SessionCreateParams": ["accountID", "autoName", "name", "projectID", "prompt", "workspace"],
            "SessionPreviewParams": ["name", "projectID", "prompt", "workspace"],
            "WorkspacePreview": ["autoNamed", "branch", "directoryName", "kind", "name"],
            "SessionRenameParams": ["branch", "name", "sessionID"],
            "ProjectBranches": ["branches", "defaultBase"],
            "BranchInfo": ["checkedOutIn", "name"],
        ],
        38: [
            "Session": [
                "accountID", "agents", "createdAt", "id", "lastActivityAt", "layout", "name", "namePending", "projectID", "status",
                "terminals", "unread", "workspace",
            ],
            "SessionCreateParams": ["accountID", "autoName", "name", "projectID", "prompt", "workspace"],
            "SessionPreviewParams": ["name", "projectID", "prompt", "workspace"],
            "WorkspacePreview": ["autoNamed", "branch", "directoryName", "kind", "name"],
            "SessionRenameParams": ["branch", "name", "sessionID"],
            "ProjectBranches": ["branches", "defaultBase"],
            "BranchInfo": ["checkedOutIn", "name"],
        ],
        39: [
            "Session": [
                "accountID", "agents", "createdAt", "id", "lastActivityAt", "layout", "name", "namePending", "projectID", "status",
                "terminals", "unread", "workspace",
            ],
            "SessionCreateParams": ["accountID", "autoName", "name", "projectID", "prompt", "provider", "workspace"],
            "SessionPreviewParams": ["name", "projectID", "prompt", "workspace"],
            "WorkspacePreview": ["autoNamed", "branch", "directoryName", "kind", "name"],
            "SessionRenameParams": ["branch", "name", "sessionID"],
            "ProjectBranches": ["branches", "defaultBase"],
            "BranchInfo": ["checkedOutIn", "name"],
        ],
        40: [
            "Session": [
                "accountID", "agents", "createdAt", "git", "id", "lastActivityAt", "layout", "name", "namePending", "projectID", "status",
                "terminals", "unread", "workspace",
            ],
            "SessionCreateParams": ["accountID", "autoName", "name", "projectID", "prompt", "provider", "workspace"],
            "SessionPreviewParams": ["name", "projectID", "prompt", "workspace"],
            "WorkspacePreview": ["autoNamed", "branch", "directoryName", "kind", "name"],
            "SessionRenameParams": ["branch", "name", "sessionID"],
            "ProjectBranches": ["branches", "defaultBase"],
            "BranchInfo": ["checkedOutIn", "name"],
        ],
        41: [
            "Session": [
                "accountID", "agents", "createdAt", "git", "id", "lastActivityAt", "layout", "name", "namePending", "projectID", "status",
                "terminals", "unread", "workspace",
            ],
            "SessionCreateParams": ["accountID", "autoName", "name", "projectID", "prompt", "provider", "workspace"],
            "SessionPreviewParams": ["name", "projectID", "prompt", "workspace"],
            "WorkspacePreview": ["autoNamed", "branch", "directoryName", "kind", "name"],
            "SessionRenameParams": ["branch", "name", "sessionID"],
            "ProjectBranches": ["branches", "defaultBase"],
            "BranchInfo": ["checkedOutIn", "name"],
            // `restart` added (#140); pinned from here.
            "SetAccountParams": ["accountID", "restart", "sessionID"],
        ],
        42: [
            "Session": [
                "accountID", "agents", "createdAt", "git", "id", "lastActivityAt", "layout", "name", "namePending", "projectID", "status",
                "terminals", "unread", "workspace",
            ],
            "SessionCreateParams": ["accountID", "autoName", "name", "projectID", "prompt", "provider", "workspace"],
            "SessionPreviewParams": ["name", "projectID", "prompt", "workspace"],
            "WorkspacePreview": ["autoNamed", "branch", "directoryName", "kind", "name"],
            "SessionRenameParams": ["branch", "name", "sessionID"],
            "ProjectBranches": ["branches", "defaultBase"],
            "BranchInfo": ["checkedOutIn", "name"],
            "SetAccountParams": ["accountID", "restart", "sessionID"],
        ],
        43: [
            "Session": [
                "accountID", "agents", "createdAt", "git", "id", "lastActivityAt", "layout", "name", "namePending", "projectID", "status",
                "terminals", "unread", "workspace",
            ],
            "SessionCreateParams": ["accountID", "autoName", "name", "projectID", "prompt", "provider", "workspace"],
            "SessionPreviewParams": ["name", "projectID", "prompt", "workspace"],
            "WorkspacePreview": ["autoNamed", "branch", "directoryName", "kind", "name"],
            "SessionRenameParams": ["branch", "name", "sessionID"],
            "ProjectBranches": ["branches", "defaultBase"],
            "BranchInfo": ["checkedOutIn", "name"],
            "SetAccountParams": ["accountID", "restart", "sessionID"],
        ],
        44: [
            "Session": [
                "accountID", "agents", "createdAt", "git", "id", "lastActivityAt", "layout", "name", "namePending", "projectID", "status",
                "terminals", "unread", "workspace",
            ],
            "SessionCreateParams": ["accountID", "autoName", "name", "projectID", "prompt", "provider", "workspace"],
            "SessionPreviewParams": ["name", "projectID", "prompt", "workspace"],
            "WorkspacePreview": ["autoNamed", "branch", "directoryName", "kind", "name"],
            "SessionRenameParams": ["branch", "name", "sessionID"],
            "ProjectBranches": ["branches", "defaultBase"],
            "BranchInfo": ["checkedOutIn", "name"],
            "SetAccountParams": ["accountID", "restart", "sessionID"],
        ],
        45: [
            "Session": [
                "accountID", "agents", "createdAt", "git", "id", "lastActivityAt", "layout", "name", "namePending", "projectID", "status",
                "terminals", "unread", "workspace",
            ],
            "SessionCreateParams": ["accountID", "autoName", "name", "projectID", "prompt", "provider", "workspace"],
            "SessionPreviewParams": ["name", "projectID", "prompt", "workspace"],
            "WorkspacePreview": ["autoNamed", "branch", "directoryName", "kind", "name"],
            "SessionRenameParams": ["branch", "name", "sessionID"],
            "ProjectBranches": ["branches", "defaultBase"],
            "BranchInfo": ["checkedOutIn", "name"],
            "SetAccountParams": ["accountID", "restart", "sessionID"],
        ],
        46: [
            "Session": [
                "accountID", "agents", "createdAt", "git", "id", "lastActivityAt", "layout", "name", "namePending", "projectID", "status",
                "terminals", "unread", "workspace",
            ],
            "SessionCreateParams": ["accountID", "autoName", "name", "projectID", "prompt", "provider", "workspace"],
            "SessionPreviewParams": ["name", "projectID", "prompt", "workspace"],
            "WorkspacePreview": ["autoNamed", "branch", "directoryName", "kind", "name"],
            "SessionRenameParams": ["branch", "name", "sessionID"],
            "ProjectBranches": ["branches", "defaultBase"],
            "BranchInfo": ["checkedOutIn", "name"],
            "SetAccountParams": ["accountID", "restart", "sessionID"],
        ],
        47: [
            "Session": [
                "accountID", "agents", "createdAt", "git", "id", "lastActivityAt", "layout", "name", "namePending", "projectID", "status",
                "terminals", "unread", "workspace",
            ],
            "SessionCreateParams": ["accountID", "autoName", "name", "projectID", "prompt", "provider", "workspace"],
            "SessionPreviewParams": ["name", "projectID", "prompt", "workspace"],
            "WorkspacePreview": ["autoNamed", "branch", "directoryName", "kind", "name"],
            "SessionRenameParams": ["branch", "name", "sessionID"],
            "ProjectBranches": ["branches", "defaultBase"],
            "BranchInfo": ["checkedOutIn", "name"],
            "SetAccountParams": ["accountID", "restart", "sessionID"],
        ],
        48: [
            "Session": [
                "accountID", "agents", "createdAt", "git", "id", "lastActivityAt", "layout", "name", "namePending", "projectID", "status",
                "terminals", "unread", "workspace",
            ],
            "SessionCreateParams": ["accountID", "autoName", "name", "projectID", "prompt", "provider", "workspace"],
            "SessionPreviewParams": ["name", "projectID", "prompt", "workspace"],
            "WorkspacePreview": ["autoNamed", "branch", "directoryName", "kind", "name"],
            "SessionRenameParams": ["branch", "name", "sessionID"],
            "ProjectBranches": ["branches", "defaultBase"],
            "BranchInfo": ["checkedOutIn", "name"],
            "SetAccountParams": ["accountID", "restart", "sessionID"],
        ],
        49: [
            "Session": [
                "accountID", "agents", "createdAt", "git", "id", "lastActivityAt", "layout", "name", "namePending", "projectID", "status",
                "terminals", "unread", "workspace",
            ],
            "SessionCreateParams": ["accountID", "autoName", "name", "projectID", "prompt", "provider", "workspace"],
            "SessionPreviewParams": ["name", "projectID", "prompt", "workspace"],
            "WorkspacePreview": ["autoNamed", "branch", "directoryName", "kind", "name"],
            "SessionRenameParams": ["branch", "name", "sessionID"],
            "ProjectBranches": ["branches", "defaultBase"],
            "BranchInfo": ["checkedOutIn", "name"],
            "SetAccountParams": ["accountID", "restart", "sessionID"],
        ],
        50: [
            "Session": [
                "accountID", "agents", "browserTabs", "createdAt", "git", "id", "lastActivityAt", "layout", "name", "namePending", "projectID",
                "status", "terminals", "unread", "workspace",
            ],
            "SessionCreateParams": ["accountID", "autoName", "name", "projectID", "prompt", "provider", "workspace"],
            "SessionPreviewParams": ["name", "projectID", "prompt", "workspace"],
            "WorkspacePreview": ["autoNamed", "branch", "directoryName", "kind", "name"],
            "SessionRenameParams": ["branch", "name", "sessionID"],
            "ProjectBranches": ["branches", "defaultBase"],
            "BranchInfo": ["checkedOutIn", "name"],
            "SetAccountParams": ["accountID", "restart", "sessionID"],
        ],
        51: [
            "Session": [
                "accountID", "agents", "browserTabs", "createdAt", "git", "id", "lastActivityAt", "layout", "name", "namePending", "projectID",
                "status", "terminals", "unread", "workspace",
            ],
            "SessionCreateParams": ["accountID", "autoName", "name", "projectID", "prompt", "provider", "workspace"],
            "SessionPreviewParams": ["name", "projectID", "prompt", "workspace"],
            "WorkspacePreview": ["autoNamed", "branch", "directoryName", "kind", "name"],
            "SessionRenameParams": ["branch", "name", "sessionID"],
            "ProjectBranches": ["branches", "defaultBase"],
            "BranchInfo": ["checkedOutIn", "name"],
            "SetAccountParams": ["accountID", "restart", "sessionID"],
        ],
        52: [
            "Session": [
                "accountID", "agents", "browserTabs", "createdAt", "git", "id", "lastActivityAt", "layout", "name", "namePending", "projectID",
                "status", "terminals", "unread", "workspace",
            ],
            "SessionCreateParams": ["accountID", "autoName", "name", "projectID", "prompt", "provider", "workspace"],
            "SessionPreviewParams": ["name", "projectID", "prompt", "workspace"],
            "WorkspacePreview": ["autoNamed", "branch", "directoryName", "kind", "name"],
            "SessionRenameParams": ["branch", "name", "sessionID"],
            "ProjectBranches": ["branches", "defaultBase"],
            "BranchInfo": ["checkedOutIn", "name"],
            "SetAccountParams": ["accountID", "restart", "sessionID"],
        ],
        53: [
            "Session": [
                "accountID", "agents", "browserTabs", "createdAt", "git", "id", "lastActivityAt", "layout", "name", "namePending", "projectID",
                "status", "terminals", "unread", "workspace",
            ],
            "SessionCreateParams": ["accountID", "autoName", "name", "projectID", "prompt", "provider", "workspace"],
            "SessionPreviewParams": ["name", "projectID", "prompt", "workspace"],
            "WorkspacePreview": ["autoNamed", "branch", "directoryName", "kind", "name"],
            "SessionRenameParams": ["branch", "name", "sessionID"],
            "ProjectBranches": ["branches", "defaultBase"],
            "BranchInfo": ["checkedOutIn", "name"],
            "SetAccountParams": ["accountID", "restart", "sessionID"],
        ],
        54: [
            "Session": [
                "accountID", "agents", "browserTabs", "createdAt", "git", "id", "lastActivityAt", "layout", "name", "namePending", "projectID",
                "status", "terminals", "unread", "workspace",
            ],
            "SessionCreateParams": ["accountID", "autoName", "name", "projectID", "prompt", "provider", "workspace"],
            "SessionPreviewParams": ["name", "projectID", "prompt", "workspace"],
            "WorkspacePreview": ["autoNamed", "branch", "directoryName", "kind", "name"],
            "SessionRenameParams": ["branch", "name", "sessionID"],
            "ProjectBranches": ["branches", "defaultBase"],
            "BranchInfo": ["checkedOutIn", "name"],
            "SetAccountParams": ["accountID", "restart", "sessionID"],
        ],
        55: [
            "Session": [
                "accountID", "agents", "browserTabs", "createdAt", "git", "id", "lastActivityAt", "layout", "name", "namePending", "projectID",
                "status", "terminals", "unread", "workspace",
            ],
            "SessionCreateParams": ["accountID", "autoName", "name", "projectID", "prompt", "provider", "workspace"],
            "SessionPreviewParams": ["name", "projectID", "prompt", "workspace"],
            "WorkspacePreview": ["autoNamed", "branch", "directoryName", "kind", "name"],
            "SessionRenameParams": ["branch", "name", "sessionID"],
            "ProjectBranches": ["branches", "defaultBase"],
            "BranchInfo": ["checkedOutIn", "name"],
            "SetAccountParams": ["accountID", "restart", "sessionID"],
        ],
        56: [
            "Session": [
                "accountID", "agents", "browserTabs", "createdAt", "git", "id", "lastActivityAt", "layout", "name", "namePending", "projectID",
                "status", "terminals", "unread", "workspace",
            ],
            "SessionCreateParams": ["accountID", "autoName", "name", "projectID", "prompt", "provider", "workspace"],
            "SessionPreviewParams": ["name", "projectID", "prompt", "workspace"],
            "WorkspacePreview": ["autoNamed", "branch", "directoryName", "kind", "name"],
            "SessionRenameParams": ["branch", "name", "sessionID"],
            "ProjectBranches": ["branches", "defaultBase"],
            "BranchInfo": ["checkedOutIn", "name"],
            "SetAccountParams": ["accountID", "restart", "sessionID"],
        ],
        57: [
            "Session": [
                "accountID", "agents", "browserTabs", "createdAt", "git", "id", "lastActivityAt", "layout", "name", "namePending", "projectID",
                "status", "terminals", "unread", "workspace",
            ],
            "SessionCreateParams": ["accountID", "autoName", "name", "projectID", "prompt", "provider", "workspace"],
            "SessionPreviewParams": ["name", "projectID", "prompt", "workspace"],
            "WorkspacePreview": ["autoNamed", "branch", "directoryName", "kind", "name"],
            "SessionRenameParams": ["branch", "name", "sessionID"],
            "ProjectBranches": ["branches", "defaultBase"],
            "BranchInfo": ["checkedOutIn", "name"],
            "SetAccountParams": ["accountID", "restart", "sessionID"],
        ],
        58: [
            "Session": [
                "accountID", "agents", "browserTabs", "createdAt", "git", "id", "lastActivityAt", "layout", "name", "namePending", "projectID",
                "status", "terminals", "unread", "workspace",
            ],
            "SessionCreateParams": ["accountID", "autoName", "name", "projectID", "prompt", "provider", "workspace"],
            "SessionPreviewParams": ["name", "projectID", "prompt", "workspace"],
            "WorkspacePreview": ["autoNamed", "branch", "directoryName", "kind", "name"],
            "SessionRenameParams": ["branch", "name", "sessionID"],
            "ProjectBranches": ["branches", "defaultBase"],
            "BranchInfo": ["checkedOutIn", "name"],
            "SetAccountParams": ["accountID", "restart", "sessionID"],
        ],
        59: [
            "Session": [
                "accountID", "agents", "browserTabs", "createdAt", "git", "id", "lastActivityAt", "layout", "name", "namePending", "projectID",
                "status", "terminals", "unread", "workspace",
            ],
            "SessionCreateParams": ["accountID", "autoName", "name", "projectID", "prompt", "provider", "workspace"],
            "SessionPreviewParams": ["name", "projectID", "prompt", "workspace"],
            "WorkspacePreview": ["autoNamed", "branch", "directoryName", "kind", "name"],
            "SessionRenameParams": ["branch", "name", "sessionID"],
            "ProjectBranches": ["branches", "defaultBase"],
            "BranchInfo": ["checkedOutIn", "name"],
            "SetAccountParams": ["accountID", "restart", "sessionID"],
        ],
        60: [
            "Session": [
                "accountID", "agents", "browserTabs", "createdAt", "git", "id", "lastActivityAt", "layout", "name", "namePending", "projectID",
                "status", "terminals", "unread", "workspace",
            ],
            "SessionCreateParams": ["accountID", "autoName", "name", "projectID", "prompt", "provider", "workspace"],
            "SessionPreviewParams": ["name", "projectID", "prompt", "workspace"],
            "WorkspacePreview": ["autoNamed", "branch", "directoryName", "kind", "name"],
            "SessionRenameParams": ["branch", "name", "sessionID"],
            "ProjectBranches": ["branches", "defaultBase"],
            "BranchInfo": ["checkedOutIn", "name"],
            "SetAccountParams": ["accountID", "restart", "sessionID"],
        ],
        61: [
            "Session": [
                "accountID", "agents", "browserTabs", "createdAt", "git", "id", "lastActivityAt", "layout", "name", "namePending", "projectID",
                "status", "terminals", "unread", "workspace",
            ],
            "SessionCreateParams": ["accountID", "autoName", "name", "projectID", "prompt", "provider", "workspace"],
            "SessionPreviewParams": ["name", "projectID", "prompt", "workspace"],
            "WorkspacePreview": ["autoNamed", "branch", "directoryName", "kind", "name"],
            "SessionRenameParams": ["branch", "name", "sessionID"],
            "ProjectBranches": ["branches", "defaultBase"],
            "BranchInfo": ["checkedOutIn", "name"],
            "SetAccountParams": ["accountID", "restart", "sessionID"],
        ],
        62: [
            "Session": [
                "accountID", "agents", "browserTabs", "createdAt", "git", "id", "lastActivityAt", "layout", "name", "namePending", "projectID",
                "status", "terminals", "unread", "workspace",
            ],
            "SessionCreateParams": ["accountID", "autoName", "name", "projectID", "prompt", "provider", "workspace"],
            "SessionPreviewParams": ["name", "projectID", "prompt", "workspace"],
            "WorkspacePreview": ["autoNamed", "branch", "directoryName", "kind", "name"],
            "SessionRenameParams": ["branch", "name", "sessionID"],
            "ProjectBranches": ["branches", "defaultBase"],
            "BranchInfo": ["checkedOutIn", "name"],
            "SetAccountParams": ["accountID", "restart", "sessionID"],
        ],
        63: [
            "Session": [
                "accountID", "agents", "browserTabs", "createdAt", "git", "id", "lastActivityAt", "layout", "name", "namePending", "projectID", "retitle",
                "status", "terminals", "unread", "workspace",
            ],
            "SessionCreateParams": ["accountID", "autoName", "name", "projectID", "prompt", "provider", "workspace"],
            "SessionPreviewParams": ["name", "projectID", "prompt", "workspace"],
            "WorkspacePreview": ["autoNamed", "branch", "directoryName", "kind", "name"],
            "SessionRenameParams": ["branch", "name", "sessionID"],
            "ProjectBranches": ["branches", "defaultBase"],
            "BranchInfo": ["checkedOutIn", "name"],
            "SetAccountParams": ["accountID", "restart", "sessionID"],
        ],
        64: [
            "Session": [
                "accountID", "agents", "browserTabs", "createdAt", "git", "id", "lastActivityAt", "layout", "name", "namePending", "projectID", "retitle",
                "status", "terminals", "unread", "workspace",
            ],
            "SessionCreateParams": ["accountID", "autoName", "name", "projectID", "prompt", "provider", "workspace"],
            "SessionPreviewParams": ["name", "projectID", "prompt", "workspace"],
            "WorkspacePreview": ["autoNamed", "branch", "directoryName", "kind", "name"],
            "SessionRenameParams": ["branch", "name", "sessionID"],
            "ProjectBranches": ["branches", "defaultBase"],
            "BranchInfo": ["checkedOutIn", "name"],
            "SetAccountParams": ["accountID", "restart", "sessionID"],
        ],
        65: [
            "Session": [
                "accountID", "agents", "browserTabs", "createdAt", "git", "id", "lastActivityAt", "layout", "name", "namePending", "projectID", "retitle",
                "status", "terminals", "unread", "workspace",
            ],
            "SessionCreateParams": ["accountID", "autoName", "name", "projectID", "prompt", "provider", "workspace"],
            "SessionPreviewParams": ["name", "projectID", "prompt", "workspace"],
            "WorkspacePreview": ["autoNamed", "branch", "directoryName", "kind", "name"],
            "SessionRenameParams": ["branch", "name", "sessionID"],
            "ProjectBranches": ["branches", "defaultBase"],
            "BranchInfo": ["checkedOutIn", "name"],
            "SetAccountParams": ["accountID", "restart", "sessionID"],
        ],
        66: [
            "Session": [
                "accountID", "agents", "browserTabs", "createdAt", "git", "id", "lastActivityAt", "layout", "name", "namePending", "projectID", "retitle",
                "status", "terminals", "unread", "workspace",
            ],
            "SessionCreateParams": ["accountID", "autoName", "name", "projectID", "prompt", "provider", "workspace"],
            "SessionPreviewParams": ["name", "projectID", "prompt", "workspace"],
            "WorkspacePreview": ["autoNamed", "branch", "directoryName", "kind", "name"],
            "SessionRenameParams": ["branch", "name", "sessionID"],
            "ProjectBranches": ["branches", "defaultBase"],
            "BranchInfo": ["checkedOutIn", "name"],
            "SetAccountParams": ["accountID", "restart", "sessionID"],
        ],
        67: [
            "Session": [
                "accountID", "agents", "browserTabs", "createdAt", "git", "id", "lastActivityAt", "layout", "name", "namePending", "projectID", "retitle",
                "simulatorTabs", "status", "terminals", "unread", "workspace",
            ],
            "SessionCreateParams": ["accountID", "autoName", "name", "projectID", "prompt", "provider", "workspace"],
            "SessionPreviewParams": ["name", "projectID", "prompt", "workspace"],
            "WorkspacePreview": ["autoNamed", "branch", "directoryName", "kind", "name"],
            "SessionRenameParams": ["branch", "name", "sessionID"],
            "ProjectBranches": ["branches", "defaultBase"],
            "BranchInfo": ["checkedOutIn", "name"],
            "SetAccountParams": ["accountID", "restart", "sessionID"],
        ],
        68: [
            "Session": [
                "accountID", "agents", "browserTabs", "createdAt", "git", "id", "lastActivityAt", "layout", "name", "namePending", "projectID", "retitle",
                "simulatorTabs", "status", "terminals", "unread", "workspace",
            ],
            "SessionCreateParams": ["accountID", "autoName", "name", "projectID", "prompt", "provider", "workspace"],
            "SessionPreviewParams": ["name", "projectID", "prompt", "workspace"],
            "WorkspacePreview": ["autoNamed", "branch", "directoryName", "kind", "name"],
            "SessionRenameParams": ["branch", "name", "sessionID"],
            "ProjectBranches": ["branches", "defaultBase"],
            "BranchInfo": ["checkedOutIn", "name"],
            "SetAccountParams": ["accountID", "restart", "sessionID"],
        ],
        69: [
            "Session": [
                "accountID", "agents", "browserTabs", "createdAt", "git", "id", "lastActivityAt", "layout", "name", "namePending", "projectID", "retitle",
                "simulatorTabs", "status", "terminals", "unread", "workspace",
            ],
            "SessionCreateParams": ["accountID", "autoName", "name", "projectID", "prompt", "provider", "workspace"],
            "SessionPreviewParams": ["name", "projectID", "prompt", "workspace"],
            "WorkspacePreview": ["autoNamed", "branch", "directoryName", "kind", "name"],
            "SessionRenameParams": ["branch", "name", "sessionID"],
            "ProjectBranches": ["branches", "defaultBase"],
            "BranchInfo": ["checkedOutIn", "name"],
            "SetAccountParams": ["accountID", "restart", "sessionID"],
        ],
        70: [
            "Session": [
                "accountID", "agents", "browserTabs", "createdAt", "git", "id", "lastActivityAt", "layout", "name", "namePending", "projectID", "retitle",
                "simulatorTabs", "status", "terminals", "unread", "workspace",
            ],
            "SessionCreateParams": ["accountID", "autoName", "name", "projectID", "prompt", "provider", "workspace"],
            "SessionPreviewParams": ["name", "projectID", "prompt", "workspace"],
            "WorkspacePreview": ["autoNamed", "branch", "directoryName", "kind", "name"],
            "SessionRenameParams": ["branch", "name", "sessionID"],
            "ProjectBranches": ["branches", "defaultBase"],
            "BranchInfo": ["checkedOutIn", "name"],
            "SetAccountParams": ["accountID", "restart", "sessionID"],
        ],
        71: [
            "Session": [
                "accountID", "agents", "browserTabs", "createdAt", "git", "id", "lastActivityAt", "layout", "name", "namePending", "projectID", "retitle",
                "simulatorTabs", "status", "terminals", "unread", "workspace",
            ],
            "SessionCreateParams": ["accountID", "autoName", "name", "projectID", "prompt", "provider", "workspace"],
            "SessionPreviewParams": ["name", "projectID", "prompt", "workspace"],
            "WorkspacePreview": ["autoNamed", "branch", "directoryName", "kind", "name"],
            "SessionRenameParams": ["branch", "name", "sessionID"],
            "ProjectBranches": ["branches", "defaultBase"],
            "BranchInfo": ["checkedOutIn", "name"],
            "SetAccountParams": ["accountID", "restart", "sessionID"],
        ],
        72: [
            "Session": [
                "accountID", "agents", "browserTabs", "createdAt", "git", "id", "lastActivityAt", "layout", "name", "namePending", "projectID", "retitle",
                "simulatorTabs", "status", "terminals", "unread", "workspace",
            ],
            "SessionCreateParams": ["accountID", "autoName", "name", "projectID", "prompt", "provider", "workspace"],
            "SessionPreviewParams": ["name", "projectID", "prompt", "workspace"],
            "WorkspacePreview": ["autoNamed", "branch", "directoryName", "kind", "name"],
            "SessionRenameParams": ["branch", "name", "sessionID"],
            "ProjectBranches": ["branches", "defaultBase"],
            "BranchInfo": ["checkedOutIn", "name"],
            "SetAccountParams": ["accountID", "restart", "sessionID"],
        ],
        73: [
            "Session": [
                "accountID", "agents", "browserTabs", "createdAt", "git", "id", "lastActivityAt", "layout", "name", "namePending", "projectID", "retitle",
                "simulatorTabs", "status", "terminals", "unread", "workspace",
            ],
            "SessionCreateParams": ["accountID", "autoName", "name", "projectID", "prompt", "provider", "workspace"],
            "SessionPreviewParams": ["name", "projectID", "prompt", "workspace"],
            "WorkspacePreview": ["autoNamed", "branch", "directoryName", "kind", "name"],
            "SessionRenameParams": ["branch", "name", "sessionID"],
            "ProjectBranches": ["branches", "defaultBase"],
            "BranchInfo": ["checkedOutIn", "name"],
            "SetAccountParams": ["accountID", "restart", "sessionID"],
        ],
        74: [
            "Session": [
                "accountID", "agents", "browserTabs", "createdAt", "git", "id", "lastActivityAt", "layout", "name", "namePending", "projectID", "retitle",
                "simulatorTabs", "status", "terminals", "unread", "workspace",
            ],
            "SessionCreateParams": ["accountID", "autoName", "name", "projectID", "prompt", "provider", "workspace"],
            "SessionPreviewParams": ["name", "projectID", "prompt", "workspace"],
            "WorkspacePreview": ["autoNamed", "branch", "directoryName", "kind", "name"],
            "SessionRenameParams": ["branch", "name", "sessionID"],
            "ProjectBranches": ["branches", "defaultBase"],
            "BranchInfo": ["checkedOutIn", "name"],
            "SetAccountParams": ["accountID", "restart", "sessionID"],
        ],
        75: [
            "Session": [
                "accountID", "agents", "browserTabs", "createdAt", "git", "id", "lastActivityAt", "layout", "name", "namePending", "projectID", "retitle",
                "simulatorTabs", "status", "terminals", "unread", "workspace",
            ],
            "SessionCreateParams": ["accountID", "autoName", "name", "projectID", "prompt", "provider", "workspace"],
            "SessionPreviewParams": ["name", "projectID", "prompt", "workspace"],
            "WorkspacePreview": ["autoNamed", "branch", "directoryName", "kind", "name"],
            "SessionRenameParams": ["branch", "name", "sessionID"],
            "ProjectBranches": ["branches", "defaultBase"],
            "BranchInfo": ["checkedOutIn", "name"],
            "SetAccountParams": ["accountID", "restart", "sessionID"],
        ],
        76: [
            "Session": [
                "accountID", "agents", "browserTabs", "createdAt", "git", "id", "lastActivityAt", "layout", "name", "namePending", "projectID", "retitle",
                "simulatorTabs", "status", "terminals", "unread", "workspace",
            ],
            "SessionCreateParams": ["accountID", "autoName", "name", "projectID", "prompt", "provider", "workspace"],
            "SessionPreviewParams": ["name", "projectID", "prompt", "workspace"],
            "WorkspacePreview": ["autoNamed", "branch", "directoryName", "kind", "name"],
            "SessionRenameParams": ["branch", "name", "sessionID"],
            "ProjectBranches": ["branches", "defaultBase"],
            "BranchInfo": ["checkedOutIn", "name"],
            "SetAccountParams": ["accountID", "restart", "sessionID"],
        ],
        77: [
            "Session": [
                "accountID", "agents", "browserTabs", "createdAt", "git", "id", "lastActivityAt", "layout", "name", "namePending", "projectID", "retitle",
                "simulatorTabs", "status", "terminals", "unread", "workspace",
            ],
            "SessionCreateParams": ["accountID", "autoName", "name", "projectID", "prompt", "provider", "workspace"],
            "SessionPreviewParams": ["name", "projectID", "prompt", "workspace"],
            "WorkspacePreview": ["autoNamed", "branch", "directoryName", "kind", "name"],
            "SessionRenameParams": ["branch", "name", "sessionID"],
            "ProjectBranches": ["branches", "defaultBase"],
            "BranchInfo": ["checkedOutIn", "name"],
            "SetAccountParams": ["accountID", "restart", "sessionID"],
        ],
        78: [
            "Session": [
                "accountID", "agents", "browserTabs", "createdAt", "git", "id", "lastActivityAt", "layout", "name", "namePending", "projectID", "retitle",
                "simulatorTabs", "status", "terminals", "unread", "workspace",
            ],
            "SessionCreateParams": ["accountID", "autoName", "name", "projectID", "prompt", "provider", "workspace"],
            "SessionPreviewParams": ["name", "projectID", "prompt", "workspace"],
            "WorkspacePreview": ["autoNamed", "branch", "directoryName", "kind", "name"],
            "SessionRenameParams": ["branch", "name", "sessionID"],
            "ProjectBranches": ["branches", "defaultBase"],
            "BranchInfo": ["checkedOutIn", "name"],
            "SetAccountParams": ["accountID", "restart", "sessionID"],
        ],
        79: [
            "Session": [
                "accountID", "agents", "browserTabs", "createdAt", "git", "id", "lastActivityAt", "layout", "name", "namePending", "projectID", "retitle",
                "simulatorTabs", "status", "terminals", "unread", "workspace",
            ],
            "SessionCreateParams": ["accountID", "autoName", "name", "projectID", "prompt", "provider", "workspace"],
            "SessionPreviewParams": ["name", "projectID", "prompt", "workspace"],
            "WorkspacePreview": ["autoNamed", "branch", "directoryName", "kind", "name"],
            "SessionRenameParams": ["branch", "name", "sessionID"],
            "ProjectBranches": ["branches", "defaultBase"],
            "BranchInfo": ["checkedOutIn", "name"],
            "SetAccountParams": ["accountID", "restart", "sessionID"],
        ],
        80: [
            "Session": [
                "accountID", "agents", "browserTabs", "createdAt", "git", "id", "lastActivityAt", "layout", "name", "namePending", "projectID", "retitle",
                "simulatorTabs", "status", "terminals", "unread", "workspace",
            ],
            "SessionCreateParams": ["accountID", "autoName", "name", "projectID", "prompt", "provider", "workspace"],
            "SessionPreviewParams": ["name", "projectID", "prompt", "workspace"],
            "WorkspacePreview": ["autoNamed", "branch", "directoryName", "kind", "name"],
            "SessionRenameParams": ["branch", "name", "sessionID"],
            "ProjectBranches": ["branches", "defaultBase"],
            "BranchInfo": ["checkedOutIn", "name"],
            "SetAccountParams": ["accountID", "restart", "sessionID"],
        ],
        81: [
            "Session": [
                "accountID", "agents", "browserTabs", "createdAt", "git", "id", "lastActivityAt", "layout", "name", "namePending", "projectID", "retitle",
                "simulatorTabs", "status", "terminals", "unread", "workspace",
            ],
            "SessionCreateParams": ["accountID", "autoName", "name", "projectID", "prompt", "provider", "workspace"],
            "SessionPreviewParams": ["name", "projectID", "prompt", "workspace"],
            "WorkspacePreview": ["autoNamed", "branch", "directoryName", "kind", "name"],
            "SessionRenameParams": ["branch", "name", "sessionID"],
            "ProjectBranches": ["branches", "defaultBase"],
            "BranchInfo": ["checkedOutIn", "name"],
            "SetAccountParams": ["accountID", "restart", "sessionID"],
        ],
        82: [
            "Session": [
                "accountID", "agents", "browserTabs", "createdAt", "git", "id", "lastActivityAt", "layout", "name", "namePending", "projectID", "retitle",
                "simulatorTabs", "status", "terminals", "unread", "workspace",
            ],
            "SessionCreateParams": ["accountID", "autoName", "name", "projectID", "prompt", "provider", "workspace"],
            "SessionPreviewParams": ["name", "projectID", "prompt", "workspace"],
            "WorkspacePreview": ["autoNamed", "branch", "directoryName", "kind", "name"],
            "SessionRenameParams": ["branch", "name", "sessionID"],
            "ProjectBranches": ["branches", "defaultBase"],
            "BranchInfo": ["checkedOutIn", "name"],
            "SetAccountParams": ["accountID", "restart", "sessionID"],
        ],
        83: [
            "Session": [
                "accountID", "agents", "browserTabs", "createdAt", "git", "id", "lastActivityAt", "layout", "name", "namePending", "projectID", "retitle",
                "simulatorTabs", "status", "terminals", "unread", "workspace",
            ],
            "SessionCreateParams": ["accountID", "autoName", "name", "projectID", "prompt", "provider", "workspace"],
            "SessionPreviewParams": ["name", "projectID", "prompt", "workspace"],
            "WorkspacePreview": ["autoNamed", "branch", "directoryName", "kind", "name"],
            "SessionRenameParams": ["branch", "name", "sessionID"],
            "ProjectBranches": ["branches", "defaultBase"],
            "BranchInfo": ["checkedOutIn", "name"],
            "SetAccountParams": ["accountID", "restart", "sessionID"],
        ],
        84: [
            "Session": [
                "accountID", "agents", "browserTabs", "createdAt", "git", "id", "lastActivityAt", "layout", "name", "namePending", "projectID", "retitle",
                "simulatorTabs", "status", "terminals", "unread", "workspace",
            ],
            "SessionCreateParams": ["accountID", "autoName", "name", "projectID", "prompt", "provider", "workspace"],
            "SessionPreviewParams": ["name", "projectID", "prompt", "workspace"],
            "WorkspacePreview": ["autoNamed", "branch", "directoryName", "kind", "name"],
            "SessionRenameParams": ["branch", "name", "sessionID"],
            "ProjectBranches": ["branches", "defaultBase"],
            "BranchInfo": ["checkedOutIn", "name"],
            "SetAccountParams": ["accountID", "restart", "sessionID"],
        ],
        85: [
            "Session": [
                "accountID", "agents", "browserTabs", "createdAt", "git", "id", "lastActivityAt", "layout", "name", "namePending", "projectID", "retitle",
                "simulatorTabs", "status", "terminals", "unread", "workspace",
            ],
            "SessionCreateParams": ["accountID", "autoName", "name", "projectID", "prompt", "provider", "workspace"],
            "SessionPreviewParams": ["name", "projectID", "prompt", "workspace"],
            "WorkspacePreview": ["autoNamed", "branch", "directoryName", "kind", "name"],
            "SessionRenameParams": ["branch", "name", "sessionID"],
            "ProjectBranches": ["branches", "defaultBase"],
            "BranchInfo": ["checkedOutIn", "name"],
            "SetAccountParams": ["accountID", "restart", "sessionID"],
        ],
        86: [
            "Session": [
                "accountID", "agents", "browserTabs", "createdAt", "git", "id", "lastActivityAt", "layout", "name", "namePending", "projectID", "retitle",
                "simulatorTabs", "status", "terminals", "unread", "workspace",
            ],
            "SessionCreateParams": ["accountID", "autoName", "name", "projectID", "prompt", "provider", "workspace"],
            "SessionPreviewParams": ["name", "projectID", "prompt", "workspace"],
            "WorkspacePreview": ["autoNamed", "branch", "directoryName", "kind", "name"],
            "SessionRenameParams": ["branch", "name", "sessionID"],
            "ProjectBranches": ["branches", "defaultBase"],
            "BranchInfo": ["checkedOutIn", "name"],
            "SetAccountParams": ["accountID", "restart", "sessionID"],
        ],
        87: [
            "Session": [
                "accountID", "agents", "browserTabs", "createdAt", "git", "id", "lastActivityAt", "layout", "name", "namePending", "projectID", "retitle",
                "simulatorTabs", "status", "terminals", "unread", "workspace",
            ],
            "SessionCreateParams": ["accountID", "autoName", "name", "projectID", "prompt", "provider", "workspace"],
            "SessionPreviewParams": ["name", "projectID", "prompt", "workspace"],
            "WorkspacePreview": ["autoNamed", "branch", "directoryName", "kind", "name"],
            "SessionRenameParams": ["branch", "name", "sessionID"],
            "ProjectBranches": ["branches", "defaultBase"],
            "BranchInfo": ["checkedOutIn", "name"],
            "SetAccountParams": ["accountID", "restart", "sessionID"],
        ],
        88: [
            "Session": [
                "accountID", "agents", "browserTabs", "createdAt", "git", "id", "lastActivityAt", "layout", "name", "namePending", "previewTabs", "projectID",
                "retitle", "simulatorTabs", "status", "terminals", "unread", "workspace",
            ],
            "SessionCreateParams": ["accountID", "autoName", "name", "projectID", "prompt", "provider", "workspace"],
            "SessionPreviewParams": ["name", "projectID", "prompt", "workspace"],
            "WorkspacePreview": ["autoNamed", "branch", "directoryName", "kind", "name"],
            "SessionRenameParams": ["branch", "name", "sessionID"],
            "ProjectBranches": ["branches", "defaultBase"],
            "BranchInfo": ["checkedOutIn", "name"],
            "SetAccountParams": ["accountID", "restart", "sessionID"],
        ],
        89: [
            "Session": [
                "accountID", "agents", "browserTabs", "createdAt", "git", "id", "lastActivityAt", "layout", "name", "namePending", "previewTabs", "projectID",
                "retitle", "simulatorTabs", "status", "terminals", "unread", "workspace",
            ],
            "SessionCreateParams": ["accountID", "autoName", "name", "projectID", "prompt", "provider", "workspace"],
            "SessionPreviewParams": ["name", "projectID", "prompt", "workspace"],
            "WorkspacePreview": ["autoNamed", "branch", "directoryName", "kind", "name"],
            "SessionRenameParams": ["branch", "name", "sessionID"],
            "ProjectBranches": ["branches", "defaultBase"],
            "BranchInfo": ["checkedOutIn", "name"],
            "SetAccountParams": ["accountID", "restart", "sessionID"],
        ],
        90: [
            "Session": [
                "accountID", "agents", "browserTabs", "createdAt", "git", "id", "lastActivityAt", "layout", "name", "namePending", "previewTabs", "projectID",
                "retitle", "simulatorTabs", "status", "terminals", "unread", "workspace",
            ],
            "SessionCreateParams": ["accountID", "autoName", "name", "projectID", "prompt", "provider", "workspace"],
            "SessionPreviewParams": ["name", "projectID", "prompt", "workspace"],
            "WorkspacePreview": ["autoNamed", "branch", "directoryName", "kind", "name"],
            "SessionRenameParams": ["branch", "name", "sessionID"],
            "ProjectBranches": ["branches", "defaultBase"],
            "BranchInfo": ["checkedOutIn", "name"],
            "SetAccountParams": ["accountID", "restart", "sessionID"],
        ],
        91: [
            "Session": [
                "accountID", "agents", "browserTabs", "createdAt", "git", "id", "lastActivityAt", "layout", "name", "namePending", "previewTabs", "projectID",
                "retitle", "simulatorTabs", "status", "terminals", "unread", "workspace",
            ],
            "SessionCreateParams": ["accountID", "autoName", "name", "projectID", "prompt", "provider", "workspace"],
            "SessionPreviewParams": ["name", "projectID", "prompt", "workspace"],
            "WorkspacePreview": ["autoNamed", "branch", "directoryName", "kind", "name"],
            "SessionRenameParams": ["branch", "name", "sessionID"],
            "ProjectBranches": ["branches", "defaultBase"],
            "BranchInfo": ["checkedOutIn", "name"],
            "SetAccountParams": ["accountID", "restart", "sessionID"],
        ],
        92: [
            "Session": [
                "accountID", "agents", "browserTabs", "createdAt", "git", "id", "lastActivityAt", "layout", "name", "namePending", "previewTabs", "projectID",
                "retitle", "simulatorTabs", "status", "terminals", "unread", "workspace",
            ],
            "SessionCreateParams": ["accountID", "autoName", "name", "projectID", "prompt", "provider", "workspace"],
            "SessionPreviewParams": ["name", "projectID", "prompt", "workspace"],
            "WorkspacePreview": ["autoNamed", "branch", "directoryName", "kind", "name"],
            "SessionRenameParams": ["branch", "name", "sessionID"],
            "ProjectBranches": ["branches", "defaultBase"],
            "BranchInfo": ["checkedOutIn", "name"],
            "SetAccountParams": ["accountID", "restart", "sessionID"],
        ],
        93: [
            "Session": [
                "accountID", "agents", "browserTabs", "createdAt", "git", "id", "lastActivityAt", "layout", "name", "namePending", "previewTabs", "projectID",
                "retitle", "simulatorTabs", "status", "terminals", "unread", "workspace",
            ],
            "SessionCreateParams": ["accountID", "autoName", "name", "projectID", "prompt", "provider", "workspace"],
            "SessionPreviewParams": ["name", "projectID", "prompt", "workspace"],
            "WorkspacePreview": ["autoNamed", "branch", "directoryName", "kind", "name"],
            "SessionRenameParams": ["branch", "name", "sessionID"],
            "ProjectBranches": ["branches", "defaultBase"],
            "BranchInfo": ["checkedOutIn", "name"],
            "SetAccountParams": ["accountID", "restart", "sessionID"],
        ],
        94: [
            "Session": [
                "accountID", "agents", "browserTabs", "createdAt", "git", "id", "lastActivityAt", "layout", "name", "namePending", "previewTabs", "projectID",
                "retitle", "simulatorTabs", "status", "terminals", "unread", "workspace",
            ],
            "SessionCreateParams": ["accountID", "autoName", "name", "projectID", "prompt", "provider", "workspace"],
            "SessionPreviewParams": ["name", "projectID", "prompt", "workspace"],
            "WorkspacePreview": ["autoNamed", "branch", "directoryName", "kind", "name"],
            "SessionRenameParams": ["branch", "name", "sessionID"],
            "ProjectBranches": ["branches", "defaultBase"],
            "BranchInfo": ["checkedOutIn", "name"],
            "SetAccountParams": ["accountID", "restart", "sessionID"],
        ],
        95: [
            "Session": [
                "accountID", "agents", "browserTabs", "createdAt", "git", "id", "lastActivityAt", "layout", "name", "namePending", "previewTabs", "projectID",
                "retitle", "simulatorTabs", "status", "terminals", "unread", "workspace",
            ],
            "SessionCreateParams": ["accountID", "autoName", "name", "projectID", "prompt", "provider", "workspace"],
            "SessionPreviewParams": ["name", "projectID", "prompt", "workspace"],
            "WorkspacePreview": ["autoNamed", "branch", "directoryName", "kind", "name"],
            "SessionRenameParams": ["branch", "name", "sessionID"],
            "ProjectBranches": ["branches", "defaultBase"],
            "BranchInfo": ["checkedOutIn", "name"],
            "SetAccountParams": ["accountID", "restart", "sessionID"],
        ],
        96: [
            "Session": [
                "accountID", "agents", "browserTabs", "createdAt", "git", "id", "lastActivityAt", "layout", "name", "namePending", "previewTabs", "projectID",
                "retitle", "simulatorTabs", "status", "terminals", "unread", "workspace",
            ],
            "SessionCreateParams": ["accountID", "autoName", "name", "projectID", "prompt", "provider", "workspace"],
            "SessionPreviewParams": ["name", "projectID", "prompt", "workspace"],
            "WorkspacePreview": ["autoNamed", "branch", "directoryName", "kind", "name"],
            "SessionRenameParams": ["branch", "name", "sessionID"],
            "ProjectBranches": ["branches", "defaultBase"],
            "BranchInfo": ["checkedOutIn", "name"],
            "SetAccountParams": ["accountID", "restart", "sessionID"],
        ],
        97: [
            "Session": [
                "accountID", "agents", "browserTabs", "createdAt", "git", "id", "lastActivityAt", "layout", "name", "namePending", "previewTabs", "projectID",
                "retitle", "simulatorTabs", "status", "terminals", "unread", "workspace",
            ],
            "SessionCreateParams": ["accountID", "autoName", "name", "projectID", "prompt", "provider", "workspace"],
            "SessionPreviewParams": ["name", "projectID", "prompt", "workspace"],
            "WorkspacePreview": ["autoNamed", "branch", "directoryName", "kind", "name"],
            "SessionRenameParams": ["branch", "name", "sessionID"],
            "ProjectBranches": ["branches", "defaultBase"],
            "BranchInfo": ["checkedOutIn", "name"],
            "SetAccountParams": ["accountID", "restart", "sessionID"],
        ],
        98: [
            "Session": [
                "accountID", "agents", "browserTabs", "createdAt", "git", "id", "lastActivityAt", "layout", "name", "namePending", "previewTabs", "projectID",
                "retitle", "simulatorTabs", "status", "terminals", "unread", "workspace",
            ],
            "SessionCreateParams": ["accountID", "autoName", "name", "projectID", "prompt", "provider", "workspace"],
            "SessionPreviewParams": ["name", "projectID", "prompt", "workspace"],
            "WorkspacePreview": ["autoNamed", "branch", "directoryName", "kind", "name"],
            "SessionRenameParams": ["branch", "name", "sessionID"],
            "ProjectBranches": ["branches", "defaultBase"],
            "BranchInfo": ["checkedOutIn", "name"],
            "SetAccountParams": ["accountID", "restart", "sessionID"],
        ],
    ]

    static let existingBranchEncodings: [Int: String] = [
        37: #"{"existingBranch":{"name":"x"}}"#,
        38: #"{"existingBranch":{"name":"x"}}"#,
        39: #"{"existingBranch":{"name":"x"}}"#,
        40: #"{"existingBranch":{"name":"x"}}"#,
        41: #"{"existingBranch":{"name":"x"}}"#,
        42: #"{"existingBranch":{"name":"x"}}"#,
        43: #"{"existingBranch":{"name":"x"}}"#,
        44: #"{"existingBranch":{"name":"x"}}"#,
        45: #"{"existingBranch":{"name":"x"}}"#,
        46: #"{"existingBranch":{"name":"x"}}"#,
        47: #"{"existingBranch":{"name":"x"}}"#,
        48: #"{"existingBranch":{"name":"x"}}"#,
        49: #"{"existingBranch":{"name":"x"}}"#,
        50: #"{"existingBranch":{"name":"x"}}"#,
        51: #"{"existingBranch":{"name":"x"}}"#,
        52: #"{"existingBranch":{"name":"x"}}"#,
        53: #"{"existingBranch":{"name":"x"}}"#,
        54: #"{"existingBranch":{"name":"x"}}"#,
        55: #"{"existingBranch":{"name":"x"}}"#,
        56: #"{"existingBranch":{"name":"x"}}"#,
        57: #"{"existingBranch":{"name":"x"}}"#,
        58: #"{"existingBranch":{"name":"x"}}"#,
        59: #"{"existingBranch":{"name":"x"}}"#,
        60: #"{"existingBranch":{"name":"x"}}"#,
        61: #"{"existingBranch":{"name":"x"}}"#,
        62: #"{"existingBranch":{"name":"x"}}"#,
        63: #"{"existingBranch":{"name":"x"}}"#,
        64: #"{"existingBranch":{"name":"x"}}"#,
        65: #"{"existingBranch":{"name":"x"}}"#,
        66: #"{"existingBranch":{"name":"x"}}"#,
        67: #"{"existingBranch":{"name":"x"}}"#,
        68: #"{"existingBranch":{"name":"x"}}"#,
        69: #"{"existingBranch":{"name":"x"}}"#,
        70: #"{"existingBranch":{"name":"x"}}"#,
        71: #"{"existingBranch":{"name":"x"}}"#,
        72: #"{"existingBranch":{"name":"x"}}"#,
        73: #"{"existingBranch":{"name":"x"}}"#,
        74: #"{"existingBranch":{"name":"x"}}"#,
        75: #"{"existingBranch":{"name":"x"}}"#,
        76: #"{"existingBranch":{"name":"x"}}"#,
        77: #"{"existingBranch":{"name":"x"}}"#,
        78: #"{"existingBranch":{"name":"x"}}"#,
        79: #"{"existingBranch":{"name":"x"}}"#,
        80: #"{"existingBranch":{"name":"x"}}"#,
        81: #"{"existingBranch":{"name":"x"}}"#,
        82: #"{"existingBranch":{"name":"x"}}"#,
        83: #"{"existingBranch":{"name":"x"}}"#,
        84: #"{"existingBranch":{"name":"x"}}"#,
        85: #"{"existingBranch":{"name":"x"}}"#,
        86: #"{"existingBranch":{"name":"x"}}"#,
        87: #"{"existingBranch":{"name":"x"}}"#,
        88: #"{"existingBranch":{"name":"x"}}"#,
        89: #"{"existingBranch":{"name":"x"}}"#,
        90: #"{"existingBranch":{"name":"x"}}"#,
        91: #"{"existingBranch":{"name":"x"}}"#,
        92: #"{"existingBranch":{"name":"x"}}"#,
        93: #"{"existingBranch":{"name":"x"}}"#,
        94: #"{"existingBranch":{"name":"x"}}"#,
        95: #"{"existingBranch":{"name":"x"}}"#,
        96: #"{"existingBranch":{"name":"x"}}"#,
        97: #"{"existingBranch":{"name":"x"}}"#,
        98: #"{"existingBranch":{"name":"x"}}"#,
    ]

    @Test func currentVersionMatchesItsPinnedPromptFirstFields() throws {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let host = HostID(rawValue: "h")
        let project = ProjectID(host: host, local: "p")
        let date = Date(timeIntervalSince1970: 0)
        var session = Session(
            id: SessionID(host: host, local: "s"), projectID: project, name: "n", workspace: .root, status: .idle, agents: [],
            createdAt: date, lastActivityAt: date, unread: true, accountID: AccountID("acc"), namePending: true,
            git: GitSummary(branch: "main")
        )
        session.layout = session.effectiveLayout
        session.retitle = Retitle(turnsLeft: 3, renameBranch: true, prompt: "/ptr:issue 217")
        session.browserTabs = [BrowserTab(id: BrowserTabID(host: host, local: "b"), url: "https://example.com", title: "t")]
        session.simulatorTabs = [SimulatorTab(id: SimulatorTabID(host: host, local: "sim"), udid: "U")]
        session.previewTabs = [PreviewTab(id: PreviewTabID(host: host, local: "pv"), path: "a.md")]
        let current = try [
            "Session": keys(session),
            "SessionCreateParams": keys(SessionCreateParams(
                projectID: project, name: "n", workspace: .root, accountID: AccountID("acc"), prompt: "p", autoName: true, provider: .claude
            )),
            "SessionPreviewParams": keys(SessionPreviewParams(projectID: project, name: "n", workspace: .root, prompt: "p")),
            "WorkspacePreview": keys(WorkspacePreview(kind: .worktree, branch: "b", directoryName: "d", name: "n", autoNamed: true)),
            "SessionRenameParams": keys(SessionRenameParams(sessionID: session.id, name: "n", branch: "b")),
            "ProjectBranches": keys(ProjectBranches(branches: [], defaultBase: "HEAD")),
            "BranchInfo": keys(BranchInfo(name: "b", checkedOutIn: "/x")),
            "SetAccountParams": keys(SetAccountParams(sessionID: session.id, accountID: AccountID("acc"), restart: true)),
        ]
        #expect(Self.promptFirstFieldSurfaces[ProtocolVersion.current] == current)
        let encoded = try PercolatorJSON.encoder().encode(WorkspaceRequest.existingBranch(name: "x"))
        #expect(Self.existingBranchEncodings[ProtocolVersion.current] == String(decoding: encoded, as: UTF8.self))
    }
}
