import XCTest

extension PercolatorUITestCase {
    private static let claudeFixtures = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()
        .appending(path: "packages/PercolatorCore/Tests/PercolatorCoreTests/Fixtures/claude")

    /// Where the question fake `claude` writes the `control_response` it received.
    var questionAnswerFile: URL { daemon.home.appending(path: "question-answer.txt") }

    /// A fake `claude` replaying the recorded `ask-question-preview` turn (#407): one `AskUserQuestion` ("Which card
    /// layout do you prefer?", options Stacked / Side by side, each with an ASCII preview). After the prompt it prints the
    /// turn up to its `can_use_tool` request, waits for the daemon's `control_response` (written to `questionAnswerFile`),
    /// writes Claude's recorded transcript of that turn (session id swapped for its own) under `claudeConfigDirectory`,
    /// then prints the rest (the answered tool result, the closing text, `result`) and idles. A daemon restart then rebuilds
    /// the conversation from that transcript. Returns the question's tool use id. `secondQuestion` adds "Which accent
    /// colour?" (Blue / Orange) to the request, for tests that page (#594); don't submit it (the transcript has one).
    /// `question` replaces the recorded question's text in the live turn (#583; plain text: no quotes or backslashes, it
    /// goes into the JSON as is).
    /// A deny (Skip, #939) gets Claude's error result for it ("The user skipped this question") and the turn's end, no
    /// transcript; an interrupt while it waits gets the interrupted tool result and a failed `result`.
    @discardableResult
    func installQuestionFakeClaude(secondQuestion: Bool = false, question: String? = nil) throws -> String {
        let recordedQuestion = "Which card layout do you prefer?"
        var lines = try String(contentsOf: Self.claudeFixtures.appending(path: "ask-question-preview.jsonl"), encoding: .utf8)
            .split(separator: "\n").map { line in
                question.map { line.replacingOccurrences(of: recordedQuestion, with: $0) } ?? String(line)
            }
        let requestIndex = try XCTUnwrap(lines.firstIndex { $0.contains(#""subtype":"can_use_tool""#) }, "no can_use_tool in the fixture")
        if secondQuestion {
            let end = #""multiSelect":false}]}"#
            XCTAssertTrue(lines[requestIndex].contains(end), "the fixture's question list changed shape")
            let accent = #"{"question":"Which accent colour?","header":"Accent","options":[{"label":"Blue","description":"Calm"},"#
                + #"{"label":"Orange","description":"Warm"}],"multiSelect":true}"#
            lines[requestIndex] = lines[requestIndex].replacingOccurrences(of: end, with: #""multiSelect":false},"# + accent + "]}")
        }
        let request = try JSONSerialization.jsonObject(with: Data(lines[requestIndex].utf8)) as? [String: Any]
        let toolUseID = try XCTUnwrap((request?["request"] as? [String: Any])?["tool_use_id"] as? String)
        let initLine = try JSONSerialization.jsonObject(with: Data(try XCTUnwrap(lines.first).utf8)) as? [String: Any]
        let recordedID = try XCTUnwrap(initLine?["session_id"] as? String)

        let first = daemon.home.appending(path: "question-turn.jsonl")
        let rest = daemon.home.appending(path: "question-turn-after.jsonl")
        let transcript = daemon.home.appending(path: "question-transcript.jsonl")
        let skipped = daemon.home.appending(path: "question-turn-skipped.jsonl")
        let interrupted = daemon.home.appending(path: "question-turn-interrupted.jsonl")
        try (lines[...requestIndex].joined(separator: "\n") + "\n").write(to: first, atomically: true, encoding: .utf8)
        try (lines[(requestIndex + 1)...].joined(separator: "\n") + "\n").write(to: rest, atomically: true, encoding: .utf8)
        func toolError(_ text: String) -> String {
            #"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","content":"\#(text)","is_error":true,"tool_use_id":"\#(toolUseID)"}]},"parent_tool_use_id":null,"session_id":"\#(recordedID)"}"#
        }
        let result = try XCTUnwrap(lines.last { $0.contains(#""type":"result""#) }, "no result in the fixture")
        try (toolError("Error: The user skipped this question") + "\n" + result + "\n").write(to: skipped, atomically: true, encoding: .utf8)
        try (toolError("[Request interrupted by user for tool use]") + "\n"
             + #"{"type":"result","subtype":"error_during_execution","is_error":true,"duration_ms":5,"total_cost_usd":0,"session_id":"\#(recordedID)"}"#
             + "\n").write(to: interrupted, atomically: true, encoding: .utf8)
        try FileManager.default.copyItem(at: Self.claudeFixtures.appending(path: "transcript-ask-question-preview.jsonl"), to: transcript)

        let home = daemon.home.path
        let script = daemon.home.appending(path: "fake-claude-question")
        try """
        #!/bin/zsh -f
        \(Self.awaitPrompt)
        args=("$@")
        for i in {1..$#args}; do
          if [[ $args[i] == --session-id || $args[i] == --resume ]]; then id=$args[i+1]; fi
        done
        dir=${CLAUDE_CONFIG_DIR:-$HOME/.claude}
        # Only ever inside the test's throwaway home: the real ~/.claude stays untouched.
        case $dir in
          (\(home)/*|/private\(home)/*) ;;
          (*) print -r -- "fake claude: refusing to write a transcript under $dir" >&2; exit 1 ;;
        esac
        sed "s/\(recordedID)/$id/g" \(first.path)
        while IFS= read -r input || exit 0; do
          if [[ $input == *'"subtype":"interrupt"'* ]]; then
            sed "s/\(recordedID)/$id/g" \(interrupted.path)
            while IFS= read -r input; do :; done
          fi
          if [[ $input == *'"type":"control_response"'* ]]; then print -r -- "$input" > '\(questionAnswerFile.path)'; break; fi
        done
        if [[ $input == *'"behavior":"deny"'* ]]; then
          sed "s/\(recordedID)/$id/g" \(skipped.path)
          while IFS= read -r input; do :; done
        fi
        cwd=${PWD:A}
        folder=$dir/projects/${cwd//[^A-Za-z0-9]/-}
        mkdir -p $folder
        sed "s/\(recordedID)/$id/g" \(transcript.path) > $folder/$id.jsonl
        sed "s/\(recordedID)/$id/g" \(rest.path)
        while IFS= read -r input; do :; done

        """.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        try writeConfig(binary: script, isolatingClaudeConfig: true)
        return toolUseID
    }

    /// Where the several-calls fake writes the daemon's `control_response`s, one a line, once it has all of them.
    var questionAnswersFile: URL { daemon.home.appending(path: "question-answers.jsonl") }
    private var lastQuestionCallGate: URL { daemon.home.appending(path: "question-last-call") }

    /// Lets the several-calls fake make its last call.
    func releaseLastQuestionCall() throws { try Data().write(to: lastQuestionCallGate) }

    /// A fake `claude` making one `AskUserQuestion` call per entry of `counts` in one turn (#1703), each its own
    /// `can_use_tool` request (`ask-1`, `ask-2`…) with that many questions ("Question 1-1?", options One / Two). The last
    /// call waits for `releaseLastQuestionCall()`. Once every request is answered it prints their results and the
    /// recorded turn's end ("Stacked. …").
    func installSeveralQuestionCallsFakeClaude(counts: [Int]) throws {
        let lines = try String(contentsOf: Self.claudeFixtures.appending(path: "ask-question-preview.jsonl"), encoding: .utf8)
            .split(separator: "\n").map(String.init)
        let recordedResult = try XCTUnwrap(lines.firstIndex { $0.contains(#""type":"tool_result""#) }, "no tool result in the fixture")
        func line(_ object: [String: Any]) throws -> String {
            String(decoding: try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]), as: UTF8.self)
        }
        var calls: [String] = [], results: [String] = []
        for (index, count) in counts.enumerated() {
            let call = index + 1
            let input: [String: Any] = ["questions": (1...count).map { number in
                ["question": "Question \(call)-\(number)?", "header": "Topic \(call)-\(number)", "multiSelect": false,
                 "options": [["label": "One", "description": "The first"], ["label": "Two", "description": "The second"]]] as [String: Any]
            }]
            let use: [String: Any] = ["type": "tool_use", "id": "toolu_ask\(call)", "name": "AskUserQuestion", "input": input]
            let message: [String: Any] = ["id": "msg_asks", "type": "message", "role": "assistant", "model": "claude-haiku-5-5", "content": [use]]
            let request: [String: Any] = ["subtype": "can_use_tool", "tool_name": "AskUserQuestion", "input": input, "tool_use_id": "toolu_ask\(call)"]
            calls.append(try line(["type": "assistant", "message": message, "session_id": "fake", "uuid": "ask-message-\(call)"]) + "\n"
                         + line(["type": "control_request", "request_id": "ask-\(call)", "request": request]) + "\n")
            let result: [String: Any] = ["type": "tool_result", "tool_use_id": "toolu_ask\(call)", "content": "The user answered"]
            results.append(try line(["type": "user", "message": ["role": "user", "content": [result]] as [String: Any], "session_id": "fake",
                                     "uuid": "ask-result-\(call)"]))
        }
        let first = daemon.home.appending(path: "question-calls.jsonl")
        let last = daemon.home.appending(path: "question-call-last.jsonl")
        let rest = daemon.home.appending(path: "question-calls-after.jsonl")
        try (try XCTUnwrap(lines.first) + "\n" + calls.dropLast().joined()).write(to: first, atomically: true, encoding: .utf8)
        try XCTUnwrap(calls.last).write(to: last, atomically: true, encoding: .utf8)
        try ((results + lines[(recordedResult + 1)...]).joined(separator: "\n") + "\n").write(to: rest, atomically: true, encoding: .utf8)

        let script = daemon.home.appending(path: "fake-claude-questions")
        try """
        #!/bin/zsh -f
        \(Self.awaitPrompt)
        cat '\(first.path)'
        until [[ -e '\(lastQuestionCallGate.path)' ]]; do sleep 0.1; done
        cat '\(last.path)'
        answered=0
        while (( answered < \(counts.count) )); do
          IFS= read -r input || exit 0
          if [[ $input == *'"type":"control_response"'* ]]; then
            print -r -- "$input" >> '\(questionAnswersFile.path).part'
            (( answered += 1 ))
          fi
        done
        mv '\(questionAnswersFile.path).part' '\(questionAnswersFile.path)'
        cat '\(rest.path)'
        while IFS= read -r input; do :; done

        """.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        try writeConfig(binary: script)
    }
}
