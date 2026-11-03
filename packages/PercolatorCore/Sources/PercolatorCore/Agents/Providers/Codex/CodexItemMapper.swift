import Foundation
import PercolatorProtocol

/// Turns one Codex `ThreadItem` into what a conversation shows. Stateless, so live turns (`CodexConnection`) and a
/// history read (`thread/items/list`, #224's history task) map items the same way.
///
/// Each item is an assistant message of its own, under the item's id: an `agentMessage` is a text block, a `reasoning`
/// item a thinking block, and every other type a tool row whose tool use and result share that id. Tool rows are named
/// after the item type (`commandExecution`, `fileChange`, `mcpToolCall`, `webSearch`, `imageView`; `ToolSummary` knows
/// them); a type this build doesn't know becomes a generic row under its own type name, never a dropped item.
enum CodexItemMapper {
    /// The item types that are tool calls with a known shape.
    static let toolTypes: Set<String> = ["commandExecution", "fileChange", "mcpToolCall", "webSearch", "imageView"]
    /// The item types that are conversation text, not tool rows.
    static let textTypes: Set<String> = ["agentMessage", "reasoning", "userMessage"]

    /// What an item is.
    enum Kind: Equatable {
        case agentMessage
        case reasoning
        case userMessage
        /// A tool row (known or generic) named `name`.
        case tool(name: String)
    }

    static func kind(of item: JSONValue) -> Kind? {
        guard let type = item["type"]?.stringValue, !type.isEmpty, item["id"]?.stringValue?.isEmpty == false else { return nil }
        switch type {
        case "agentMessage": return .agentMessage
        case "reasoning": return .reasoning
        case "userMessage": return .userMessage
        default: return .tool(name: type)
        }
    }

    // MARK: Text

    /// An `agentMessage`'s final text.
    static func agentText(_ item: JSONValue) -> String {
        item["text"]?.stringValue ?? ""
    }

    /// A `reasoning` item's final text: its summary parts, else its raw content parts, joined by blank lines.
    static func reasoningText(_ item: JSONValue) -> String {
        let summary = (item["summary"]?.arrayValue ?? []).compactMap(\.stringValue).filter { !$0.isEmpty }
        let parts = summary.isEmpty ? (item["content"]?.arrayValue ?? []).compactMap(\.stringValue).filter { !$0.isEmpty } : summary
        return parts.joined(separator: "\n\n")
    }

    /// A `userMessage`'s text parts, nil without any. Around images (`localImage`) the parts are fragments of one prompt
    /// (joined as typed); otherwise joined by newlines.
    static func userText(_ item: JSONValue) -> String? {
        let parts = item["content"]?.arrayValue ?? []
        let texts = parts.compactMap { $0["type"]?.stringValue == "text" ? $0["text"]?.stringValue : nil }
        return texts.isEmpty ? nil : texts.joined(separator: hasImages(item) ? "" : "\n")
    }

    static func hasImages(_ item: JSONValue) -> Bool {
        (item["content"]?.arrayValue ?? []).contains { $0["type"]?.stringValue == "localImage" }
    }

    /// Placeholders (`AttachmentResolution.pathPlaceholder`) for the message's `localImage` parts that are files of an entry
    /// in the agent's own attachment `directory` (nil: none are), numbered by the token the text part right before each
    /// ends with; other paths are omitted. Any other part (a `url` image too) is ignored and ends that run: the next image
    /// has no token of its own.
    static func userImages(_ item: JSONValue, directory: URL?) -> [PromptAttachment] {
        var previousText = ""
        var images: [PromptAttachment] = []
        for part in item["content"]?.arrayValue ?? [] {
            if part["type"]?.stringValue == "text" {
                previousText = part["text"]?.stringValue ?? ""
                continue
            }
            defer { previousText = "" }
            guard part["type"]?.stringValue == "localImage", let path = part["path"]?.stringValue,
                  let placeholder = AttachmentResolution.pathPlaceholder(
                      path, directory: directory, number: AttachmentResolution.trailingTokenNumber(previousText)
                  ) else { continue }
            images.append(placeholder)
        }
        return images
    }

    /// The final assistant message for a text item (nil for an empty one, which shows nothing).
    static func finalBlocks(_ item: JSONValue, sentAt: Date?) -> AssistantBlocks? {
        guard let id = item["id"]?.stringValue else { return nil }
        let block: ContentBlock
        switch kind(of: item) {
        case .agentMessage:
            let text = agentText(item)
            guard !text.isEmpty else { return nil }
            block = .text(text)
        case .reasoning:
            let text = reasoningText(item)
            guard !text.isEmpty else { return nil }
            block = .thinking(text)
        default:
            return nil
        }
        return AssistantBlocks(messageID: id, parentToolUseID: nil, startIndex: 0, blocks: [block], sentAt: sentAt)
    }

    // MARK: Tools

    /// The tool row's use: the item's id, the type as its name and an input of the fields the row shows (capped for the
    /// wire). nil for a text item.
    static func toolUse(_ item: JSONValue) -> ToolUse? {
        guard case .tool(let name) = kind(of: item), let id = item["id"]?.stringValue else { return nil }
        return ToolUse(id: id, name: name, input: CodexWire.capped(input(of: item, type: name)))
    }

    /// The fields of `item` a tool row shows, uncapped.
    static func input(of item: JSONValue, type: String) -> JSONValue {
        var input: [String: JSONValue] = [:]
        func copy(_ keys: String...) {
            for key in keys {
                if let value = item[key], value != .null { input[key] = value }
            }
        }
        switch type {
        case "commandExecution":
            copy("command", "cwd")
            let actions = (item["commandActions"]?.arrayValue ?? []).compactMap { $0["command"]?.stringValue }
            if !actions.isEmpty { input["commandActions"] = .array(actions.map(JSONValue.string)) }
        case "fileChange":
            input["changes"] = .array((item["changes"]?.arrayValue ?? []).map(change))
        case "mcpToolCall":
            copy("server", "tool", "arguments")
        case "webSearch":
            copy("query", "action")
        case "imageView":
            copy("path")
        default:
            // A type this build doesn't know: everything but the bookkeeping, so the row still says something.
            for (key, value) in item.objectValue ?? [:] where !["id", "type", "status"].contains(key) && value != .null {
                input[key] = value
            }
        }
        return .object(input)
    }

    /// One `fileChange` change as the row shows it: `kind` flattened to its type (`add`, `delete`, `update`).
    private static func change(_ value: JSONValue) -> JSONValue {
        var change: [String: JSONValue] = [:]
        if let path = value["path"]?.stringValue { change["path"] = .string(path) }
        if let kind = value["kind"]?["type"]?.stringValue { change["kind"] = .string(kind) }
        if let movedTo = value["kind"]?["move_path"]?.stringValue { change["movePath"] = .string(movedTo) }
        if let diff = value["diff"]?.stringValue { change["diff"] = .string(diff) }
        return .object(change)
    }

    /// The result a completed tool item carries. nil for a text item.
    static func toolResult(_ item: JSONValue) -> ToolResult? {
        guard case .tool(let name) = kind(of: item), let id = item["id"]?.stringValue else { return nil }
        let status = item["status"]?.stringValue
        let failed = status == "failed" || status == "declined"
        var content: String
        var isError = failed
        switch name {
        case "commandExecution":
            content = item["aggregatedOutput"]?.stringValue ?? ""
            if let code = item["exitCode"]?.intValue, code != 0 {
                isError = true
                if content.isEmpty { content = "Exit code \(code)" }
            }
            if content.isEmpty, status == "declined" { content = "Declined" }
        case "fileChange":
            content = (item["changes"]?.arrayValue ?? []).map { change in
                let header = "\(change["kind"]?["type"]?.stringValue ?? "update") \(change["path"]?.stringValue ?? "")"
                let diff = change["diff"]?.stringValue ?? ""
                return diff.isEmpty ? header : "\(header)\n\(diff)"
            }.joined(separator: "\n")
            if content.isEmpty, status == "declined" { content = "Declined" }
        case "mcpToolCall":
            if let message = item["error"]?["message"]?.stringValue {
                isError = true
                content = message
            } else {
                content = (item["result"]?["content"]?.arrayValue ?? []).map { part in
                    part["type"]?.stringValue == "text" ? (part["text"]?.stringValue ?? "") : "[\(part["type"]?.stringValue ?? "content")]"
                }.joined(separator: "\n")
            }
        case "webSearch":
            content = item["query"]?.stringValue ?? ""
        case "imageView":
            content = item["path"]?.stringValue ?? ""
        default:
            content = status ?? ""
        }
        let (text, truncated) = CodexWire.truncated(content)
        return ToolResult(toolUseID: id, content: text, isError: isError, truncated: truncated)
    }

    /// A completed tool item's row: its use (stamped `sentAt`) and its result. nil for a text item.
    static func toolEvents(_ item: JSONValue, sentAt: Date?) -> [AgentEvent]? {
        guard let toolUse = toolUse(item), let result = toolResult(item) else { return nil }
        return [
            .assistantBlocks(AssistantBlocks(messageID: toolUse.id, parentToolUseID: nil, startIndex: 0, blocks: [.toolUse(toolUse)], sentAt: sentAt)),
            .toolResult(result),
        ]
    }

    // MARK: Turns

    /// How a turn ended, as its `turn/completed` (or a listed turn) says: `completed` is a success carrying the turn's last
    /// agent text, `interrupted` an interruption, anything else a failure named after its status with the error's message.
    static func turnResult(status: String?, durationMs: Int?, finalText: String?, errorMessage: String?) -> TurnResult {
        switch status {
        case "completed":
            TurnResult(isError: false, subtype: "success", text: finalText, durationMs: durationMs, costUSD: nil)
        case "interrupted":
            TurnResult(isError: true, subtype: "interrupted", text: nil, durationMs: durationMs, costUSD: nil)
        default:
            TurnResult(isError: true, subtype: status ?? "failed", text: errorMessage, durationMs: durationMs, costUSD: nil)
        }
    }

    /// Why a tool row never got its `item/completed`.
    enum UnfinishedReason: Equatable {
        /// The turn ended with this Codex status (`interrupted`, `failed`, …; nil: none given).
        case turnEnded(status: String?)
        /// Percolator stopped the process mid-turn.
        case stopped
        /// The process exited mid-turn.
        case exited
    }

    /// The result for a tool row whose item never completed (the turn was interrupted or failed, or the process ended):
    /// an error saying so.
    static func unfinished(toolUseID: String, reason: UnfinishedReason) -> ToolResult {
        let content = switch reason {
        case .turnEnded(status: "interrupted"): "Interrupted"
        case .turnEnded(status: "failed"): "The turn failed before this finished"
        case .turnEnded: "Didn't finish"
        case .stopped: "Stopped"
        case .exited: "Codex exited before this finished"
        }
        return ToolResult(toolUseID: toolUseID, content: content, isError: true, truncated: false)
    }
}
