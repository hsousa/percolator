import Foundation
import PercolatorProtocol

/// The JSON-RPC surface of `codex app-server` that Percolator uses (stable surface only, no `experimentalApi`): the
/// method names, the messages the daemon writes, and the lists the schema check (`CodexSchemaTests`) holds against the
/// pinned schema bundle. With `CodexConnection`, `CodexItemMapper`, `CodexAppServer` and `CodexHistory`, the only code that
/// knows Codex's wire format.
/// Messages are newline-delimited JSON without a `jsonrpc` header.
enum CodexWire {
    // MARK: Methods

    static let initialize = "initialize"
    static let initialized = "initialized"
    static let threadStart = "thread/start"
    static let threadResume = "thread/resume"
    static let turnStart = "turn/start"
    static let turnInterrupt = "turn/interrupt"
    /// A message into the running turn (#1512); refused when `expectedTurnId` isn't the active turn.
    static let turnSteer = "turn/steer"
    /// Lookups, through a short-lived app-server (`CodexHistory`). None resumes the thread: Codex (0.165.0)
    /// refuses a second writer while the agent's own server or another process holds it, and these reads work
    /// without one, from any process.
    static let threadRead = "thread/read"
    static let modelList = "model/list"
    /// The effective `config.toml`, for the CLI defaults (#668).
    static let configRead = "config/read"
    /// Accounts and sign-in (`CodexAccountClient`), through a short-lived app-server under the account's `CODEX_HOME`.
    static let accountRead = "account/read"
    static let accountLoginStart = "account/login/start"
    static let accountLoginCancel = "account/login/cancel"
    static let accountRateLimitsRead = "account/rateLimits/read"
    /// Sent when a sign-in ends (`AccountLoginCompletedNotification`); only an account app-server's hook reads it.
    static let accountLoginCompleted = "account/login/completed"

    static let commandApproval = "item/commandExecution/requestApproval"
    static let fileChangeApproval = "item/fileChange/requestApproval"
    /// An MCP server's elicitation, also how Codex asks before an MCP tool call (`_meta.codex_approval_kind`
    /// `mcp_tool_call`, #1288); answered `{action}`, never `{decision}`.
    static let mcpElicitation = "mcpServer/elicitation/request"
    /// `_meta.codex_approval_kind` of an elicitation asking to run an MCP tool.
    static let mcpToolCallApprovalKind = "mcp_tool_call"

    /// Who reviews approval requests (`ApprovalsReviewer`), sent on `thread/start`, `thread/resume` and every `turn/start`:
    /// always the person, through Percolator's approval UI, even when their Codex config says `approvals_reviewer =
    /// "auto_review"` (Codex's own reviewer would otherwise answer every escalation and Deny could never apply).
    static let approvalsReviewer = "user"

    /// The requests the daemon sends (`ClientRequest` in the schema).
    static let sentRequests: Set<String> = [
        initialize, threadStart, threadResume, turnStart, turnInterrupt, threadRead, modelList, configRead,
        accountRead, accountLoginStart, accountLoginCancel, accountRateLimitsRead,
    ]

    /// Whether an error answer says another process is the thread's writer (0.165.0 answers a `thread/resume` so,
    /// `-32600 "thread <id> already has an active writer"`, while a TUI or another app-server holds the thread).
    static func isWriterConflict(_ message: String) -> Bool {
        message.contains("already has an active writer")
    }
    /// The notifications the daemon sends (`ClientNotification`).
    static let sentNotifications: Set<String> = [initialized]
    /// The server requests answered with a decision (an elicitation with an action); every other one is refused with
    /// `methodNotFound`.
    static let approvalRequests: Set<String> = [commandApproval, fileChangeApproval, mcpElicitation]

    /// The notifications `CodexConnection` maps (`ServerNotification`).
    static let handledNotifications: Set<String> = [
        "turn/started", "turn/completed", "item/started", "item/completed", "item/agentMessage/delta",
        "item/reasoning/summaryTextDelta", "item/reasoning/summaryPartAdded", "thread/tokenUsage/updated", "account/rateLimits/updated", "error", "serverRequest/resolved",
        accountLoginCompleted, "warning", "guardianWarning", "configWarning", "deprecationNotice",
    ]

    /// Notifications that carry nothing a conversation shows (thread and account bookkeeping, the user's own hooks and MCP
    /// servers, output deltas the completed item repeats). `thread/goal/cleared` is sent on every `thread/resume`; raw reasoning
    /// text (`item/reasoning/textDelta`) isn't shown, its summary is.
    static let ignoredNotifications: Set<String> = [
        "thread/started", "thread/status/changed", "turn/diff/updated", "account/updated", "mcpServer/startupStatus/updated",
        "hook/started", "hook/completed", "remoteControl/status/changed", "skills/changed",
        "item/commandExecution/outputDelta", "thread/goal/cleared", "item/reasoning/textDelta",
        // Codex writing to, or polling (empty stdin), a command it still runs: nothing for the command's row (#1291).
        "item/commandExecution/terminalInteraction",
    ]

    /// JSON-RPC's "method not found", the answer to a server request the daemon doesn't handle.
    static let methodNotFound = -32_601

    // MARK: Messages

    /// `{id, method, params}`, newline included.
    static func request(id: String, method: String, params: [String: JSONValue]) -> Data {
        line(.object(["id": .string(id), "method": .string(method), "params": .object(params)]))
    }

    /// `{method}` (a notification, no params), newline included.
    static func notification(method: String) -> Data {
        line(.object(["method": .string(method)]))
    }

    /// The success answer to the server request `id` (echoed as the server sent it: a number, 0 included, or a string).
    static func response(id: JSONValue, result: JSONValue) -> Data {
        line(.object(["id": id, "result": result]))
    }

    /// The error answer to the server request `id`.
    static func error(id: JSONValue, code: Int, message: String) -> Data {
        line(.object(["id": id, "error": .object(["code": .number(Double(code)), "message": .string(message)])]))
    }

    static func line(_ value: JSONValue) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        // Encoding a JSONValue can't fail.
        var data = (try? encoder.encode(value)) ?? Data()
        data.append(0x0A)
        return data
    }

    // MARK: Server request ids

    /// The `PermissionRequest.id` (and unsupported-request id) for a server request id. Reversible (`rawID(fromKey:)`),
    /// so an answer always echoes the id exactly as Codex sent it: numbers (from 0) as numbers, strings as strings.
    static func key(forRawID raw: JSONValue) -> String? {
        switch raw {
        case .number(let number):
            guard let value = Int(exactly: number) else { return nil }
            return "codex-\(value)"
        case .string(let text):
            return "codex-s:\(text)"
        default:
            return nil
        }
    }

    /// The server request id a `key(forRawID:)` key stands for; nil for anything else.
    static func rawID(fromKey key: String) -> JSONValue? {
        if key.hasPrefix("codex-s:") { return .string(String(key.dropFirst("codex-s:".count))) }
        guard key.hasPrefix("codex-"), let value = Int(key.dropFirst("codex-".count)) else { return nil }
        return .number(Double(value))
    }

    // MARK: Payload limits

    /// Longest string kept inside a tool input or an unrecognized payload; longer ones are cut and say so.
    static let maxPayloadStringLength = ToolResult.maxContentLength
    /// Largest encoded size of a tool input or unrecognized payload; a bigger one is replaced by a preview, so one event
    /// stays far below the frame limit.
    static let maxPayloadBytes = 256 * 1024

    /// `value` with long strings truncated and, if still too big, replaced by `{"truncated": true, "preview": …}`.
    static func capped(_ value: JSONValue) -> JSONValue {
        let shortened = shortenStrings(value)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(shortened), data.count > maxPayloadBytes else { return shortened }
        return .object(["truncated": .bool(true), "preview": .string(String(decoding: data.prefix(4096), as: UTF8.self))])
    }

    private static func shortenStrings(_ value: JSONValue) -> JSONValue {
        switch value {
        case .string(let text):
            return .string(ProviderText.capped(text))
        case .array(let items):
            return .array(items.map(shortenStrings))
        case .object(let object):
            return .object(object.mapValues(shortenStrings))
        default:
            return value
        }
    }

    /// A `warning` or `guardianWarning` (`message`), `configWarning` or `deprecationNotice` (`summary`, then `details` on the next line)
    /// notification as a notice: warning level for the first two, info for a deprecation. Codex sends no id or time.
    /// Nil when there is no non-blank text to show.
    static func notice(method: String, params: JSONValue) -> AgentNotice? {
        let parts = method == "warning" || method == "guardianWarning" ? [params["message"]] : [params["summary"], params["details"]]
        let lines = parts.compactMap { $0?.stringValue }.filter { !$0.allSatisfy(\.isWhitespace) }
        guard !lines.isEmpty else { return nil }
        return AgentNotice(level: method == "deprecationNotice" ? .info : .warning, text: ProviderText.capped(lines.joined(separator: "\n")))
    }

    /// `text` cut to `ToolResult.maxContentLength`, and whether it was.
    static func truncated(_ text: String) -> (String, Bool) {
        guard text.count > ToolResult.maxContentLength else { return (text, false) }
        return (String(text.prefix(ToolResult.maxContentLength)), true)
    }
}

/// A Percolator permission mode as Codex's approval policy and sandbox. `thread/start` takes the sandbox in kebab case
/// (`SandboxMode`), `turn/start` as a `sandboxPolicy` object whose `type` is camel case.
struct CodexPermissions: Equatable, Sendable {
    /// The Percolator mode (`CodexProvider.modes`).
    var mode: String
    var approvalPolicy: String
    /// `thread/start.sandbox`.
    var sandbox: String
    /// `turn/start.sandboxPolicy.type`.
    var sandboxPolicyType: String

    static let readOnly = CodexPermissions(mode: "read-only", approvalPolicy: "on-request", sandbox: "read-only", sandboxPolicyType: "readOnly")
    static let auto = CodexPermissions(mode: "auto", approvalPolicy: "on-request", sandbox: "workspace-write", sandboxPolicyType: "workspaceWrite")
    static let fullAccess = CodexPermissions(
        mode: "full-access", approvalPolicy: "never", sandbox: "danger-full-access", sandboxPolicyType: "dangerFullAccess"
    )
    static let all = [readOnly, auto, fullAccess]

    /// The mode's policy; nil, an unknown mode or a Claude one (`default`, `acceptEdits`, `bypassPermissions`, `plan`, say
    /// from a global `agent.permissionMode`) is `auto`.
    static func resolve(_ mode: String?) -> CodexPermissions {
        all.first { $0.mode == mode } ?? .auto
    }

    /// The Percolator mode a thread reports (`approvalPolicy` plus its sandbox's `type`); nil for any other combination.
    static func mode(approvalPolicy: String?, sandboxType: String?) -> String? {
        all.first { $0.approvalPolicy == approvalPolicy && $0.sandboxPolicyType == sandboxType }?.mode
    }
}

/// Which model and effort a Codex launch or turn may name.
enum CodexSettings {
    /// Claude's model aliases, which a global `agent.model` may hold and Codex can't run.
    static let claudeAliases: Set<String> = ["default", "opus", "sonnet", "haiku", "opusplan", "best"]

    /// `model` when Codex can be asked for it: nil for nothing, a blank one, a Claude model id (`claude-…`) or alias.
    static func model(_ model: String?) -> String? {
        guard let model = model?.trimmingCharacters(in: .whitespacesAndNewlines), !model.isEmpty else { return nil }
        let lowered = model.lowercased()
        if lowered.hasPrefix("claude-") || claudeAliases.contains(lowered) || lowered.contains("[1m]") { return nil }
        return model
    }

    /// `effort` when it can ride on a turn: nil for nothing or a blank one.
    static func effort(_ effort: String?) -> String? {
        guard let effort = effort?.trimmingCharacters(in: .whitespacesAndNewlines), !effort.isEmpty else { return nil }
        return effort
    }
}
