import Foundation
import PercolatorProtocol
@testable import PercolatorUI

/// The newest rows of the app's large conversation (`LargeTranscript` in the UI tests, as `TranscriptBuilder` gives them
/// in the app's 167-row snapshot window): per exchange a prompt, an answer with a code block, three collapsed 32,000-character
/// tool results, an expanded Edit diff and a closing answer, four of them `/context` reports of five 40-row tables.
/// One of three generators kept in step by hand (the UI tests can't import the package's tests): this one,
/// (its bytes are mostly in the calls' inputs, which no row here shows)
/// `LargeTranscript` in `apps/mac/UITests/Support/FakeClaudeSupport.swift`, and `TranscriptScrollBenchmark.contextMessage`;
/// a change to the shape of one goes to the others.
enum TranscriptLargeConversation {
    static func filler(_ exchange: Int, line: (Int) -> String) -> String {
        var text = "Output for exchange \(exchange)\n"
        var index = 1
        while true {
            let next = line(index) + "\n"
            if text.utf8.count + next.utf8.count > 32_000 { return text }
            text += next
            index += 1
        }
    }

    static func contextMessage(exchange: Int) -> String {
        var text = "## Context Usage (exchange \(exchange))\n\n**Model:** claude-sonnet-5-5  \n**Tokens:** 52.1k / 200k (26%)\n\n"
        for section in ["Estimated usage by category", "MCP Tools", "Custom Agents", "Memory Files", "Skills"] {
            text += "### \(section)\n\n| Name | Source | Tokens |\n|------|--------|-------:|\n"
            for index in 0 ..< 40 { text += "| `item-\(index)-\(section.prefix(3))` | **plugin** | \(index * 37 + exchange) |\n" }
            text += "\n"
        }
        return text
    }

    static func markdown(exchange: Int) -> String {
        var text = "## Step \(exchange + 1): topic\n\nHere is how **topic** fits together. The entry point is `Module\(exchange + 1)`, which owns its state and "
            + "hands work to a *single* actor, so nothing races. I'll read the file, build it and look for the handlers.\n\n"
        if exchange.isMultiple(of: 2) {
            text += "- The public surface is `start()` and `stop()`.\n- Errors are typed: `ModuleError.timedOut`.\n- **Retries** back off.\n\n"
        }
        text += "```swift\nactor Module\(exchange + 1) {\n    private var retries = 3\n\n    func start() async throws {\n"
            + "        for attempt in 0 ..< retries {\n            try await connect(attempt: attempt)\n        }\n    }\n}\n```\n"
        return text
    }

    /// The app's large conversation's newest rows, as `TranscriptBuilder` gives them: per exchange a prompt, an answer, three
    /// collapsed 32k tool results, an expanded Edit diff and a closing answer (a `/context` report for four of them). The
    /// newest 167 by default (the snapshot window); 241 adds the one earlier page Load earlier brings in the UI test.
    static func rows(newest count: Int = 167) -> [TranscriptRow] {
        var rows: [TranscriptRow] = []
        for exchange in 0 ..< 60 {
            let number = exchange + 1
            let file = "/work/project/Sources/Module\(number).swift"
            rows.append(.prompt(UserMessage(id: "u-\(number)", text: "Exchange \(number): now look at the topic.", parentToolUseID: nil)))
            rows.append(.text(id: "a-\(number)", text: markdown(exchange: exchange), isStreaming: false))
            func tool(_ name: String, _ input: JSONValue, _ content: String) -> TranscriptRow {
                let id = "t-\(number)-\(name)"
                return .tool(ToolRow(id: id, name: name, input: input, result: ToolResult(toolUseID: id, content: content, isError: false, truncated: false), children: []))
            }
            rows.append(tool("Read", .object(["file_path": .string(file)]), filler(number) { "\($0)\tlet value\($0) = try await store.load(id: \(number), index: \($0))" }))
            rows.append(tool("Bash", .object(["command": .string("swift build --package-path packages/Module\(number)")]), filler(number) { "[\($0)/400] Compiling Module\(number) File\($0).swift" }))
            rows.append(tool("Grep", .object(["pattern": .string("func handle\(number)")]), filler(number) { "Sources/Module\(number)/File\($0).swift:\($0 * 3):    func handle\(number)()" }))
            rows.append(tool("Edit", .object([
                "file_path": .string(file), "old_string": .string("let retries = 3"), "new_string": .string("let retries = 5\nlet backoff = Duration.seconds(\(number))"),
            ]), "The file \(file) has been updated."))
            let closing = [46, 50, 54, 58].contains(exchange) ? contextMessage(exchange: number)
                : "That covers the topic. The change keeps **\(number)** call sites unchanged and moves the retry policy next to `Module\(number)`."
            rows.append(.text(id: "c-\(number)", text: closing, isStreaming: false))
        }
        rows.append(.text(id: "last", text: "TRANSCRIPT-LAST-MARKER", isStreaming: false))
        return Array(rows.suffix(count))
    }
}
