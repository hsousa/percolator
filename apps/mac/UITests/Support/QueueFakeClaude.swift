import Foundation

/// The fake `claude` whose first turn stays running until the daemon interrupts it (queued messages #148, the
/// restart pill #1248).
extension PercolatorUITestCase {
    /// The recorded text turn without its `result` line, so the first turn stays running; an `interrupt` control request
    /// ends it with an interrupted result, and any other non-control line (a prompt) is answered with a finished turn.
    func installQueueFakeClaude() throws {
        var lines = try String(contentsOf: Self.textTurnFixture, encoding: .utf8).split(separator: "\n").map(String.init)
        lines.removeLast()
        let turn = daemon.home.appending(path: "busy-turn.jsonl")
        try (lines.joined(separator: "\n") + "\n").write(to: turn, atomically: true, encoding: .utf8)
        let interrupted = #"{"type":"result","subtype":"error_during_execution","is_error":true,"duration_ms":5,"total_cost_usd":0}"#
        let finished = #"{"type":"result","subtype":"success","is_error":false,"result":"done","duration_ms":1,"total_cost_usd":0}"#
        let script = daemon.home.appending(path: "fake-claude-queue")
        try #"""
        #!/bin/zsh -f
        \#(Self.awaitPrompt)
        cat \#(turn.path)
        busy=1
        n=1
        while IFS= read -r input; do
          if [[ $input == *'"subtype":"interrupt"'* ]]; then
            if (( busy )); then
              busy=0
              print -r -- '\#(interrupted)'
            fi
          elif [[ $input == *'"type":"control_request"'* ]]; then
            :
          else
            n=$(( n + 1 ))
            print -r -- "{\"type\":\"assistant\",\"message\":{\"id\":\"msg_q$n\",\"role\":\"assistant\",\"content\":[{\"type\":\"text\",\"text\":\"Queued reply $n.\"}]},\"parent_tool_use_id\":null}"
            print -r -- '\#(finished)'
          fi
        done

        """#.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        try writeConfig(binary: script)
    }

    /// Installs a fake `claude` whose first turn runs forever and takes messages (#1512): each is answered with
    /// `Quick reply <n>.`, and the second one makes the turn read both.
    func installDeliveringFakeClaude() throws {
        var lines = try String(contentsOf: Self.textTurnFixture, encoding: .utf8).split(separator: "\n").map(String.init)
        lines.removeLast()
        let turn = daemon.home.appending(path: "busy-turn.jsonl")
        try (lines.joined(separator: "\n") + "\n").write(to: turn, atomically: true, encoding: .utf8)
        let script = daemon.home.appending(path: "fake-claude-delivering")
        try #"""
        #!/bin/zsh -f
        n=0
        ids=()
        while IFS= read -r input; do
          if [[ $input == *'"subtype":"initialize"'* ]]; then
            request=${${input#*\"request_id\":\"}%%\"*}
            print -r -- "{\"type\":\"control_response\",\"response\":{\"subtype\":\"success\",\"request_id\":\"$request\",\"response\":{\"capabilities\":[\"quick_reply_v1\"],\"models\":[]}}}"
          elif [[ $input == *'"type":"control_request"'* ]]; then
            :
          elif (( n == 0 )); then
            n=1
            cat \#(turn.path)
          else
            id=${${input#*\"uuid\":\"}%%\"*}
            ids+=($id)
            print -r -- "{\"type\":\"system\",\"subtype\":\"quick_reply\",\"message_uuid\":\"$id\",\"text\":\"Quick reply $n.\"}"
            n=$(( n + 1 ))
            if (( n == 3 )); then
              for id in $ids; do print -r -- "{\"type\":\"command_lifecycle\",\"command_uuid\":\"$id\",\"state\":\"started\"}"; done
            fi
          fi
        done

        """#.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        try writeConfig(binary: script)
    }
}
