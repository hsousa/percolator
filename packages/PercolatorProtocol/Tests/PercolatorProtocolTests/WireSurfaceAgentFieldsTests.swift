import Foundation
import Testing
@testable import PercolatorProtocol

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
        99: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        100: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        101: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        102: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        103: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        104: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        105: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        106: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        107: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        108: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        109: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        110: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        111: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        112: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        113: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        114: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        115: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        116: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        117: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        118: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        119: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        120: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        121: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        122: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        123: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        124: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        125: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        126: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        127: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        128: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        129: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        130: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        131: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        132: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        133: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        134: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "pendingRequest", "previousConversationIDs", "provider",
            "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        135: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        136: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        137: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        138: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        139: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        140: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        141: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "mode", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        142: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        143: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        144: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        145: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        146: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        147: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        148: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        149: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        150: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        151: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        152: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        153: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        154: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        155: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        156: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        157: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        158: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        159: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        160: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        161: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        162: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        163: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        164: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        165: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        166: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        167: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        168: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        169: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        170: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        171: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        172: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        173: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        174: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        175: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        176: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        177: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        178: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        179: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        180: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        181: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        182: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        183: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        184: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        185: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        186: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        187: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        188: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        189: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        190: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        191: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        192: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        193: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        194: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        195: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        196: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        197: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        198: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        199: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        200: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        201: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        202: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        203: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        204: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        205: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        206: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        207: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        208: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        209: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        210: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        211: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        212: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        213: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        214: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        215: [
            "context", "conversationID", "effective", "id", "lastExit", "limit", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        216: [
            "context", "conversationID", "deliversMidTurn", "effective", "id", "lastExit", "limit", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        217: [
            "context", "conversationID", "deliversMidTurn", "effective", "id", "lastExit", "limit", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        218: [
            "context", "conversationID", "deliversMidTurn", "effective", "id", "lastExit", "limit", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        219: [
            "context", "conversationID", "deliversMidTurn", "effective", "id", "lastExit", "limit", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        220: [
            "context", "conversationID", "deliversMidTurn", "effective", "id", "lastExit", "limit", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        221: [
            "context", "conversationID", "deliversMidTurn", "effective", "id", "lastExit", "limit", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        222: [
            "context", "conversationID", "deliversMidTurn", "effective", "id", "lastExit", "limit", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        223: [
            "context", "conversationID", "deliversMidTurn", "effective", "id", "lastExit", "limit", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        224: [
            "context", "conversationID", "deliversMidTurn", "effective", "id", "lastExit", "limit", "modelProblem", "pendingRequest", "previousConversationIDs",
            "provider", "runningTasks", "settings", "turn", "turnStartedAt",
        ],
        225: [
            "accountID", "activeAt", "context", "conversationID", "deliversMidTurn", "effective", "id", "lastExit", "limit", "modelProblem", "name", "outcome",
            "pendingRequest", "previousConversationIDs", "promptedAt", "provider", "runningTasks", "settings", "title", "turn", "turnStartedAt", "unread",
        ],
        226: [
            "accountID", "activeAt", "context", "conversationID", "deliversMidTurn", "effective", "id", "lastExit", "limit", "modelProblem", "name", "outcome",
            "pendingRequest", "previousConversationIDs", "promptedAt", "provider", "runningTasks", "settings", "title", "turn", "turnStartedAt", "unread",
        ],
        227: [
            "accountID", "activeAt", "addedBy", "context", "conversationID", "deliversMidTurn", "effective", "id", "lastExit", "limit", "modelProblem", "name", "outcome",
            "pendingRequest", "previousConversationIDs", "promptedAt", "provider", "runningTasks", "settings", "title", "turn", "turnStartedAt", "unread",
        ],
        228: [
            "accountID", "activeAt", "addedBy", "context", "conversationID", "deliversMidTurn", "effective", "id", "lastExit", "limit", "modelProblem", "name", "outcome",
            "pendingRequest", "previousConversationIDs", "promptedAt", "provider", "runningTasks", "settings", "title", "turn", "turnStartedAt", "unread",
        ],
        229: [
            "accountID", "activeAt", "addedBy", "context", "conversationID", "deliversMidTurn", "effective", "id", "lastExit", "limit", "modelProblem", "name", "outcome",
            "pendingRequest", "previousConversationIDs", "promptedAt", "provider", "runningTasks", "settings", "title", "turn", "turnStartedAt", "unread",
        ],
        230: [
            "accountID", "activeAt", "addedBy", "context", "conversationID", "deliversMidTurn", "effective", "id", "lastExit", "limit", "modelProblem", "name", "outcome",
            "pendingRequest", "previousConversationIDs", "promptedAt", "provider", "runningTasks", "settings", "title", "turn", "turnStartedAt", "unread",
        ],
        231: [
            "accountID", "activeAt", "addedBy", "context", "conversationID", "deliversMidTurn", "effective", "id", "lastExit", "limit", "modelProblem", "name", "outcome",
            "pendingRequest", "previousConversationIDs", "promptedAt", "provider", "runningTasks", "settings", "title", "turn", "turnStartedAt", "unread",
        ],
        232: [
            "accountID", "activeAt", "addedBy", "context", "conversationID", "deliversMidTurn", "effective", "id", "lastExit", "limit", "modelProblem", "name", "outcome",
            "pendingRequest", "previousConversationIDs", "promptedAt", "provider", "runningTasks", "settings", "title", "turn", "turnStartedAt", "unread",
        ],
        233: [
            "accountID", "activeAt", "addedBy", "context", "conversationID", "deliversMidTurn", "effective", "id", "lastExit", "limit", "modelProblem", "name", "outcome",
            "pendingRequest", "previousConversationIDs", "promptedAt", "provider", "runningTasks", "settings", "title", "turn", "turnStartedAt", "unread",
        ],
        234: [
            "accountID", "activeAt", "addedBy", "context", "conversationID", "deliversMidTurn", "effective", "id", "lastExit", "limit", "modelProblem", "name", "outcome",
            "pendingRequest", "previousConversationIDs", "promptedAt", "provider", "runningTasks", "settings", "title", "turn", "turnStartedAt", "unread",
        ],
        235: [
            "accountID", "activeAt", "addedBy", "context", "conversationID", "deliversMidTurn", "effective", "id", "lastExit", "limit", "modelProblem", "name", "outcome",
            "pendingRequest", "previousConversationIDs", "promptedAt", "provider", "runningTasks", "settings", "title", "turn", "turnStartedAt", "unread",
        ],
        236: [
            "accountID", "activeAt", "addedBy", "context", "conversationID", "deliversMidTurn", "effective", "id", "lastExit", "limit", "modelProblem", "name", "outcome",
            "pendingRequest", "previousConversationIDs", "promptedAt", "provider", "runningTasks", "settings", "title", "turn", "turnStartedAt", "unread",
        ],
        237: [
            "accountID", "activeAt", "addedBy", "context", "conversationID", "deliversMidTurn", "effective", "id", "lastExit", "limit", "modelProblem", "name", "outcome",
            "pendingRequest", "previousConversationIDs", "promptedAt", "provider", "runningTasks", "settings", "title", "turn", "turnStartedAt", "unread",
        ],
        238: [
            "accountID", "activeAt", "addedBy", "context", "conversationID", "deliversMidTurn", "effective", "id", "lastExit", "limit", "modelProblem", "name", "outcome",
            "pendingRequest", "previousConversationIDs", "promptedAt", "provider", "runningTasks", "settings", "title", "turn", "turnStartedAt", "unread",
        ],
        239: [
            "accountID", "activeAt", "addedBy", "context", "conversationID", "deliversMidTurn", "effective", "id", "lastExit", "limit", "modelProblem", "name", "outcome",
            "pendingRequest", "previousConversationIDs", "promptedAt", "provider", "runningTasks", "settings", "title", "turn", "turnStartedAt", "unread",
        ],
        240: [
            "accountID", "activeAt", "addedBy", "context", "conversationID", "deliversMidTurn", "effective", "id", "lastExit", "limit", "modelProblem", "name", "outcome",
            "pendingRequest", "previousConversationIDs", "promptedAt", "provider", "runningTasks", "settings", "title", "turn", "turnStartedAt", "unread",
        ],
        241: [
            "accountID", "activeAt", "addedBy", "context", "conversationID", "deliversMidTurn", "effective", "id", "lastExit", "limit", "modelProblem", "name", "outcome",
            "pendingRequest", "previousConversationIDs", "promptedAt", "provider", "runningTasks", "settings", "title", "turn", "turnStartedAt", "unread",
        ],
        242: [
            "accountID", "activeAt", "addedBy", "context", "conversationID", "deliversMidTurn", "effective", "id", "lastExit", "limit", "modelProblem", "name", "outcome",
            "pendingRequest", "previousConversationIDs", "promptedAt", "provider", "runningTasks", "settings", "title", "turn", "turnStartedAt", "unread",
        ],
        243: [
            "accountID", "activeAt", "addedBy", "context", "conversationID", "deliversMidTurn", "effective", "id", "lastExit", "limit", "modelProblem", "name", "outcome",
            "pendingRequest", "previousConversationIDs", "promptedAt", "provider", "runningTasks", "settings", "title", "turn", "turnStartedAt", "unread",
        ],
        244: [
            "accountID", "activeAt", "addedBy", "context", "conversationID", "deliversMidTurn", "effective", "id", "lastExit", "limit", "modelProblem", "name", "outcome",
            "pendingRequest", "previousConversationIDs", "promptedAt", "provider", "runningTasks", "settings", "title", "turn", "turnStartedAt", "unread",
        ],
        245: [
            "accountID", "activeAt", "addedBy", "context", "conversationID", "deliversMidTurn", "effective", "id", "lastExit", "limit", "modelProblem", "name", "outcome",
            "pendingRequest", "previousConversationIDs", "promptedAt", "provider", "runningTasks", "settings", "title", "turn", "turnStartedAt", "unread",
        ],
        246: [
            "accountID", "activeAt", "addedBy", "context", "conversationID", "deliversMidTurn", "effective", "id", "lastExit", "limit", "modelProblem", "name", "outcome",
            "pendingRequest", "previousConversationIDs", "promptedAt", "provider", "runningTasks", "settings", "title", "turn", "turnStartedAt", "unread",
        ],
        247: [
            "accountID", "activeAt", "addedBy", "context", "conversationID", "deliversMidTurn", "effective", "id", "lastExit", "limit", "modelProblem", "name", "outcome",
            "pendingRequest", "previousConversationIDs", "promptedAt", "provider", "runningTasks", "settings", "title", "turn", "turnStartedAt", "unread",
        ],
        248: [
            "accountID", "activeAt", "addedBy", "context", "conversationID", "deliversMidTurn", "effective", "id", "lastExit", "limit", "modelProblem", "name", "outcome",
            "pendingRequest", "previousConversationIDs", "promptedAt", "provider", "runningTasks", "settings", "title", "turn", "turnStartedAt", "unread",
        ],
        249: [
            "accountID", "activeAt", "addedBy", "context", "conversationID", "deliversMidTurn", "effective", "id", "lastExit", "limit", "modelProblem", "name", "outcome",
            "pendingRequest", "previousConversationIDs", "promptedAt", "provider", "runningTasks", "settings", "title", "turn", "turnStartedAt", "unread",
        ],
        250: [
            "accountID", "activeAt", "addedBy", "context", "conversationID", "deliversMidTurn", "effective", "id", "lastExit", "limit", "modelProblem", "name", "outcome",
            "pendingRequest", "previousConversationIDs", "promptedAt", "provider", "runningTasks", "settings", "title", "turn", "turnStartedAt", "unread",
        ],
        251: [
            "accountID", "activeAt", "addedBy", "context", "conversationID", "deliversMidTurn", "effective", "id", "lastExit", "limit", "modelProblem", "name", "outcome",
            "pendingRequest", "previousConversationIDs", "promptedAt", "provider", "runningTasks", "settings", "title", "turn", "turnStartedAt", "unread",
        ],
        252: [
            "accountID", "activeAt", "addedBy", "context", "conversationID", "deliversMidTurn", "effective", "id", "lastExit", "limit", "modelProblem", "name", "outcome",
            "pendingRequest", "previousConversationIDs", "promptedAt", "provider", "runningTasks", "settings", "title", "turn", "turnStartedAt", "unread",
        ],
        253: [
            "accountID", "activeAt", "addedBy", "context", "conversationID", "deliversMidTurn", "effective", "id", "lastExit", "limit", "modelProblem", "name", "outcome",
            "pendingRequest", "previousConversationIDs", "promptedAt", "provider", "runningTasks", "settings", "title", "turn", "turnStartedAt", "unread",
        ],
        254: [
            "accountID", "activeAt", "addedBy", "context", "conversationID", "deliversMidTurn", "effective", "id", "lastExit", "limit", "modelProblem", "name", "outcome",
            "pendingRequest", "previousConversationIDs", "promptedAt", "provider", "runningTasks", "settings", "title", "turn", "turnStartedAt", "unread",
        ],
        255: [
            "accountID", "activeAt", "addedBy", "context", "conversationID", "deliversMidTurn", "effective", "id", "lastExit", "limit", "modelProblem", "name", "outcome",
            "pendingRequest", "previousConversationIDs", "promptedAt", "provider", "runningTasks", "settings", "title", "turn", "turnStartedAt", "unread",
        ],
        256: [
            "accountID", "activeAt", "addedBy", "context", "conversationID", "deliversMidTurn", "effective", "id", "lastExit", "limit", "modelProblem", "name", "outcome",
            "pendingRequest", "previousConversationIDs", "promptedAt", "provider", "runningTasks", "settings", "title", "turn", "turnStartedAt", "unread",
        ],
        257: [
            "accountID", "activeAt", "addedBy", "context", "conversationID", "deliversMidTurn", "effective", "id", "lastExit", "limit", "modelProblem", "name", "outcome",
            "pendingRequest", "previousConversationIDs", "promptedAt", "provider", "runningTasks", "settings", "title", "turn", "turnStartedAt", "unread",
        ],
        258: [
            "accountID", "activeAt", "addedBy", "context", "conversationID", "deliversMidTurn", "effective", "id", "lastExit", "limit", "modelProblem", "name", "outcome",
            "pendingRequest", "previousConversationIDs", "promptedAt", "provider", "runningTasks", "settings", "title", "turn", "turnStartedAt", "unread",
        ],
        259: [
            "accountID", "activeAt", "addedBy", "context", "conversationID", "deliversMidTurn", "effective", "id", "lastExit", "limit", "modelProblem", "name", "outcome",
            "pendingRequest", "previousConversationIDs", "promptedAt", "provider", "runningTasks", "settings", "title", "turn", "turnStartedAt", "unread",
        ],
        260: [
            "accountID", "activeAt", "addedBy", "context", "conversationID", "deliversMidTurn", "effective", "id", "lastExit", "limit", "modelProblem", "name", "outcome",
            "pendingRequest", "previousConversationIDs", "promptedAt", "provider", "runningTasks", "settings", "title", "turn", "turnStartedAt", "unread",
        ],
        261: [
            "accountID", "activeAt", "addedBy", "context", "conversationID", "deliversMidTurn", "effective", "id", "lastExit", "limit", "modelProblem", "name", "outcome",
            "pendingRequest", "previousConversationIDs", "promptedAt", "provider", "runningTasks", "settings", "title", "turn", "turnStartedAt", "unread",
        ],
        262: [
            "accountID", "activeAt", "addedBy", "context", "conversationID", "deliversMidTurn", "effective", "id", "lastExit", "limit", "modelProblem", "name", "outcome",
            "pendingRequest", "previousConversationIDs", "promptedAt", "provider", "runningTasks", "settings", "title", "turn", "turnStartedAt", "unread",
        ],
        263: [
            "accountID", "activeAt", "addedBy", "context", "conversationID", "deliversMidTurn", "effective", "id", "lastExit", "limit", "modelProblem", "name", "outcome",
            "pendingRequest", "previousConversationIDs", "promptedAt", "provider", "runningTasks", "settings", "title", "turn", "turnStartedAt", "unread",
        ],
        264: [
            "accountID", "activeAt", "addedBy", "context", "conversationID", "deliversMidTurn", "effective", "id", "lastExit", "limit", "modelProblem", "name", "outcome",
            "pendingRequest", "previousConversationIDs", "promptedAt", "provider", "runningTasks", "settings", "title", "turn", "turnStartedAt", "unread",
        ],
        265: [
            "accountID", "activeAt", "addedBy", "context", "conversationID", "deliversMidTurn", "effective", "id", "lastExit", "limit", "modelProblem", "name", "outcome",
            "pendingRequest", "previousConversationIDs", "promptedAt", "provider", "runningTasks", "settings", "title", "turn", "turnStartedAt", "unread",
        ],
        266: [
            "accountID", "activeAt", "addedBy", "context", "conversationID", "deliversMidTurn", "effective", "id", "lastExit", "limit", "modelProblem", "name", "outcome",
            "pendingRequest", "previousConversationIDs", "promptedAt", "provider", "runningTasks", "settings", "title", "turn", "turnStartedAt", "unread",
        ],
        267: [
            "accountID", "activeAt", "addedBy", "context", "conversationID", "deliversMidTurn", "effective", "id", "lastExit", "limit", "modelProblem", "name", "outcome",
            "pendingRequest", "previousConversationIDs", "promptedAt", "provider", "runningTasks", "settings", "title", "turn", "turnStartedAt", "unread",
        ],
        268: [
            "accountID", "activeAt", "addedBy", "context", "conversationID", "deliversMidTurn", "effective", "id", "lastExit", "limit", "modelProblem", "name", "outcome",
            "pendingRequest", "previousConversationIDs", "promptedAt", "provider", "runningTasks", "settings", "title", "turn", "turnStartedAt", "unread",
        ],
        269: [
            "accountID", "activeAt", "addedBy", "context", "conversationID", "deliversMidTurn", "effective", "id", "lastExit", "limit", "modelProblem", "name", "outcome",
            "pendingRequest", "previousConversationIDs", "promptedAt", "provider", "runningTasks", "settings", "title", "turn", "turnStartedAt", "unread",
        ],
        270: [
            "accountID", "activeAt", "addedBy", "context", "conversationID", "deliversMidTurn", "effective", "id", "lastExit", "limit", "modelProblem", "name", "outcome",
            "pendingRequest", "previousConversationIDs", "promptedAt", "provider", "runningTasks", "settings", "title", "turn", "turnStartedAt", "unread",
        ],
        271: [
            "accountID", "activeAt", "addedBy", "context", "conversationID", "deliversMidTurn", "effective", "id", "lastExit", "limit", "modelProblem", "name", "outcome",
            "pendingRequest", "previousConversationIDs", "promptedAt", "provider", "runningTasks", "settings", "title", "turn", "turnStartedAt", "unread",
        ],
        272: [
            "accountID", "activeAt", "addedBy", "context", "conversationID", "deliversMidTurn", "effective", "id", "lastExit", "limit", "modelProblem", "name", "outcome",
            "pendingRequest", "previousConversationIDs", "promptedAt", "provider", "runningTasks", "settings", "title", "turn", "turnStartedAt", "unread",
        ],
        273: [
            "accountID", "activeAt", "addedBy", "context", "conversationID", "deliversMidTurn", "effective", "id", "lastExit", "limit", "modelProblem", "name", "outcome",
            "pendingRequest", "previousConversationIDs", "promptedAt", "provider", "runningTasks", "settings", "title", "turn", "turnStartedAt", "unread",
        ],
        274: [
            "accountID", "activeAt", "addedBy", "context", "conversationID", "deliversMidTurn", "effective", "id", "lastExit", "limit", "modelProblem", "name", "outcome",
            "pendingRequest", "previousConversationIDs", "promptedAt", "provider", "runningTasks", "settings", "title", "turn", "turnStartedAt", "unread",
        ],
        275: [
            "accountID", "activeAt", "addedBy", "context", "conversationID", "deliversMidTurn", "effective", "id", "lastExit", "limit", "modelProblem", "name", "outcome",
            "pendingRequest", "previousConversationIDs", "promptedAt", "provider", "runningTasks", "settings", "title", "turn", "turnStartedAt", "unread",
        ],
        276: [
            "accountID", "activeAt", "addedBy", "context", "conversationID", "deliversMidTurn", "effective", "id", "lastExit", "limit", "modelProblem", "name", "outcome",
            "pendingRequest", "previousConversationIDs", "promptedAt", "provider", "runningTasks", "settings", "title", "turn", "turnStartedAt", "unread",
        ],
        277: [
            "accountID", "activeAt", "addedBy", "context", "conversationID", "deliversMidTurn", "effective", "id", "lastExit", "limit", "modelProblem", "name", "outcome",
            "pendingRequest", "previousConversationIDs", "promptedAt", "provider", "runningTasks", "settings", "title", "turn", "turnStartedAt", "unread",
        ],
        278: [
            "accountID", "activeAt", "addedBy", "context", "conversationID", "deliversMidTurn", "effective", "id", "lastExit", "limit", "modelProblem", "name", "outcome",
            "pendingRequest", "previousConversationIDs", "promptedAt", "provider", "runningTasks", "settings", "title", "turn", "turnStartedAt", "unread",
        ],
        279: [
            "accountID", "activeAt", "addedBy", "context", "conversationID", "deliversMidTurn", "effective", "id", "lastExit", "limit", "modelProblem", "name", "outcome",
            "pendingRequest", "previousConversationIDs", "promptedAt", "provider", "runningTasks", "settings", "title", "turn", "turnStartedAt", "unread",
        ],
        280: [
            "accountID", "activeAt", "addedBy", "context", "conversationID", "deliversMidTurn", "effective", "id", "lastExit", "limit", "modelProblem", "name", "outcome",
            "pendingRequest", "previousConversationIDs", "promptedAt", "provider", "runningTasks", "settings", "title", "turn", "turnStartedAt", "unread",
        ],
    ]

    @Test func currentVersionMatchesItsPinnedAgentFields() throws {
        let agent = Agent(
            id: AgentID(host: HostID(rawValue: "h"), local: "a"), conversationID: "c", previousConversationIDs: ["p"],
            lastExit: AgentExit(reason: .crashed, message: "m", at: Date(timeIntervalSince1970: 0)), turn: .running,
            limit: AgentLimit(kind: .session), settings: AgentSettings(model: "m"), effective: AgentSettings(model: "m"),
            context: ContextUsage(usedTokens: 1), runningTasks: 1, provider: .claude,
            turnStartedAt: Date(timeIntervalSince1970: 0), pendingRequest: PendingRequestSummary(requestID: "r", kind: .approval, tool: "Bash"),
            modelProblem: AgentModelProblem(model: "m", source: .agent), deliversMidTurn: true, accountID: "acc", unread: true,
            outcome: SessionOutcome(state: .done, summary: "s", at: Date(timeIntervalSince1970: 0)), name: "n", title: "t",
            promptedAt: Date(timeIntervalSince1970: 0), activeAt: Date(timeIntervalSince1970: 0),
            addedBy: AgentID(host: HostID(rawValue: "h"), local: "b")
        )
        let json = try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(agent)) as? [String: Any]
        #expect(Self.agentFields[ProtocolVersion.current] == json?.keys.sorted())
    }
}
