import Foundation
import PercolatorProtocol

/// The demo world's turns as `claude` stream-json (#1182), written into a fixture home's `demo-turns/` as
/// `<n>.prompt` (the prompt text) + `<n>.jsonl` (the turn). The checked-in `fake-claude` replays the file whose prompt
/// the daemon's prompt line contains: up to a `can_use_tool` request, the rest once the daemon answers it.
enum DemoTurns {
    static let directoryName = "demo-turns"

    /// Writes every turn of `world` into `home/demo-turns/`.
    static func write(_ world: DemoWorld, into home: URL, now: Date = Date()) throws {
        let directory = home.appending(path: directoryName, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for (index, session) in world.sessions.enumerated() {
            guard let turn = session.turn else { continue }
            try Data(turn.prompt.utf8).write(to: directory.appending(path: "\(index).prompt"))
            let claude = world.providers?.claude
            let text = lines(for: turn, id: "demo\(index)", model: claude?.model, usage: claude?.usage, now: now).map { $0 + "\n" }.joined()
            try Data(text.utf8).write(to: directory.appending(path: "\(index).jsonl"))
        }
    }

    /// The turn's lines: init, the tool calls with their results, then the reply and the result; a waiting turn stops
    /// at its `can_use_tool` request and, once answered, ends with the tool's result and a closing line.
    /// The init names `model` (the id the status bar finds in the catalog). With `usage`, a `rate_limit_event` follows
    /// the init: how Claude reports the subscription windows, so the daemon records them as it would real ones.
    static func lines(
        for turn: DemoWorld.Turn, id: String, model: String? = nil, usage: DemoWorld.Usage? = nil, now: Date = Date()
    ) -> [String] {
        let conversation = UUID().uuidString.lowercased()
        var initLine: [String: Any] = [
            "type": "system", "subtype": "init", "cwd": "/work/project", "session_id": conversation,
            "tools": ["AskUserQuestion", "Bash", "Edit", "Read"], "mcp_servers": [], "permissionMode": "default",
        ]
        if let model { initLine["model"] = model }
        var objects: [[String: Any]] = [initLine]
        if let usage { objects.append(rateLimitEvent(usage, now: now)) }
        for (index, step) in (turn.steps ?? []).enumerated() {
            let call = "toolu_\(id)_\(index)"
            objects.append(toolUse(call, name: step.tool, input: step.input.foundation, message: "msg_\(id)_\(index)"))
            objects.append(toolResult(call, step.result))
        }
        if let approval = turn.approval {
            let call = "toolu_\(id)_approval"
            let input: [String: Any] = ["command": approval.command, "description": approval.description]
            objects.append(toolUse(call, name: "Bash", input: input, message: "msg_\(id)_approval"))
            objects.append(canUseTool(call, name: "Bash", input: input, request: "\(id)-approval"))
            objects.append(toolResult(call, "(Bash completed with no output)"))
            objects += closing("Done.", id: id, conversation: conversation)
        } else if let question = turn.question {
            let call = "toolu_\(id)_question"
            let options = question.options.map { ["label": $0.label, "description": $0.description] }
            let input: [String: Any] = [
                "questions": [["question": question.question, "header": question.header, "multiSelect": false, "options": options]],
            ]
            objects.append(toolUse(call, name: "AskUserQuestion", input: input, message: "msg_\(id)_question"))
            objects.append(canUseTool(call, name: "AskUserQuestion", input: input, request: "\(id)-question"))
            objects.append(toolResult(call, "The person answered."))
            objects += closing("Got it.", id: id, conversation: conversation)
        } else {
            objects += closing(turn.reply ?? "", id: id, conversation: conversation)
        }
        return objects.map(serialized)
    }

    private static func rateLimitEvent(_ usage: DemoWorld.Usage, now: Date) -> [String: Any] {
        func window(_ window: DemoWorld.Usage.Window) -> [String: Any] {
            ["utilization": window.utilization, "resetsAt": now.addingTimeInterval(Double(window.resetsInMinutes) * 60).timeIntervalSince1970]
        }
        return [
            "type": "rate_limit_event",
            "rate_limit_info": ["status": "allowed", "unifiedWindows": ["five_hour": window(usage.fiveHour), "seven_day": window(usage.sevenDay)]],
        ]
    }

    private static func toolUse(_ call: String, name: String, input: Any, message: String) -> [String: Any] {
        [
            "type": "assistant", "parent_tool_use_id": NSNull(),
            "message": ["id": message, "role": "assistant", "content": [["type": "tool_use", "id": call, "name": name, "input": input]]],
        ]
    }

    private static func toolResult(_ call: String, _ text: String) -> [String: Any] {
        [
            "type": "user", "parent_tool_use_id": NSNull(),
            "message": ["role": "user", "content": [["type": "tool_result", "tool_use_id": call, "content": text, "is_error": false]]],
        ]
    }

    private static func canUseTool(_ call: String, name: String, input: Any, request: String) -> [String: Any] {
        [
            "type": "control_request", "request_id": request,
            "request": ["subtype": "can_use_tool", "tool_name": name, "display_name": name, "input": input, "tool_use_id": call],
        ]
    }

    private static func closing(_ text: String, id: String, conversation: String) -> [[String: Any]] {
        [
            [
                "type": "assistant", "parent_tool_use_id": NSNull(),
                "message": ["id": "msg_\(id)_end", "role": "assistant", "content": [["type": "text", "text": text]]],
            ],
            [
                "type": "result", "subtype": "success", "is_error": false, "result": text, "duration_ms": 1, "total_cost_usd": 0,
                "session_id": conversation,
            ],
        ]
    }

    private static func serialized(_ object: [String: Any]) -> String {
        // Valid by construction (strings, numbers, arrays, objects): a failure here is a programming error.
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }
}

extension JSONValue {
    /// The value as Foundation JSON objects (`JSONSerialization` input).
    var foundation: Any {
        switch self {
        case .null: NSNull()
        case .bool(let value): value
        case .number(let value): value
        case .string(let value): value
        case .array(let values): values.map(\.foundation)
        case .object(let object): object.mapValues(\.foundation)
        }
    }
}
