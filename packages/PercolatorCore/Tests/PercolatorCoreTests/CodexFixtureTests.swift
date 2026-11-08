import Foundation
import Testing

/// The recorded Codex scenarios (#223) are well formed, match the committed schema, and still show what the spec's
/// mapping relies on; #224's provider tests build on them.
@Suite(.timeLimit(.minutes(1))) struct CodexFixtureTests {
    @Test("every scenario is a well-formed transcript of the tested version", arguments: CodexFixtures.scenarios)
    func wellFormed(name: String) throws {
        let lines = try CodexFixtures.lines(name)
        #expect(lines.count > 2)
        #expect(lines.allSatisfy { $0.direction == "in" || $0.direction == "out" })
        #expect(lines.first?.direction == "out")
        #expect(lines.first?.method == "initialize")
        #expect(lines.contains { $0.method == "initialized" })
    }

    @Test("every client message and server message is in the committed schema", arguments: CodexFixtures.scenarios)
    func matchesSchema(name: String) throws {
        let requests = try CodexFixtures.schemaMethods("ClientRequest")
        let clientNotifications = try CodexFixtures.schemaMethods("ClientNotification")
        let notifications = try CodexFixtures.schemaMethods("ServerNotification")
        let serverRequests = try CodexFixtures.schemaMethods("ServerRequest")
        for line in try CodexFixtures.lines(name) {
            guard let method = line.method else { continue }
            if line.direction == "out" {
                let known = line.id == nil ? clientNotifications : requests
                #expect(known.contains(method), "client sent \(method), not in the schema")
            } else {
                let known = line.id == nil ? notifications : serverRequests
                #expect(known.contains(method), "server sent \(method), not in the schema")
            }
        }
    }

    @Test("the recordings carry no personal data")
    func scrubbed() throws {
        for name in CodexFixtures.scenarios {
            let text = try String(contentsOf: CodexFixtures.directory.appending(path: "\(name).jsonl"), encoding: .utf8)
            #expect(!text.contains("/Users/"), "\(name) names a home directory")
            #expect(!text.contains(NSUserName()), "\(name) names the login")
        }
    }

    @Test("a turn streams text, a command and a file change, then completes")
    func turnShape() throws {
        let lines = try CodexFixtures.lines("turn").filter { $0.direction == "in" }
        let completed = lines.filter { $0.method == "item/completed" }.compactMap { line -> String? in
            ((line.message?["params"] as? [String: Any])?["item"] as? [String: Any])?["type"] as? String
        }
        #expect(completed.contains("agentMessage"))
        #expect(completed.contains("commandExecution"))
        #expect(completed.contains("fileChange"))
        #expect(lines.contains { $0.method == "item/agentMessage/delta" })
        #expect(lines.contains { $0.method == "thread/tokenUsage/updated" })
        #expect(lines.last { $0.method == "turn/completed" } != nil)
    }

    @Test("an approval is answered by the request's own id, and a decline completes the item as declined")
    func approvals() throws {
        for (name, decision) in [("approval-accept", "accept"), ("approval-decline", "decline")] {
            let lines = try CodexFixtures.lines(name)
            let request = try #require(lines.first { $0.method == "item/commandExecution/requestApproval" })
            let answer = try #require(lines.first { $0.direction == "out" && $0.method == nil && $0.id != nil })
            #expect(request.id as? Int == 0)
            #expect(answer.id as? Int == 0)
            #expect(((answer.message?["result"] as? [String: Any])?["decision"] as? String) == decision)
            #expect(lines.contains { $0.method == "serverRequest/resolved" })
        }
        let statuses = try CodexFixtures.lines("approval-decline").compactMap { line -> String? in
            guard line.method == "item/completed" else { return nil }
            let item = (line.message?["params"] as? [String: Any])?["item"] as? [String: Any]
            return item?["type"] as? String == "commandExecution" ? item?["status"] as? String : nil
        }
        #expect(statuses == ["declined"])
    }

    @Test("an interrupted turn leaves its in-flight command without a completion")
    func interrupt() throws {
        let lines = try CodexFixtures.lines("interrupt")
        let types = lines.filter { $0.method == "item/completed" }.compactMap { line in
            ((line.message?["params"] as? [String: Any])?["item"] as? [String: Any])?["type"] as? String
        }
        #expect(!types.contains("commandExecution"))
        let turn = try #require(lines.last { $0.method == "turn/completed" })
        let status = ((turn.message?["params"] as? [String: Any])?["turn"] as? [String: Any])?["status"] as? String
        #expect(status == "interrupted")
    }

    @Test("a signed-out account fails the turn with a 401 after retries")
    func authFailure() throws {
        let lines = try CodexFixtures.lines("auth-failure")
        let errors = lines.filter { $0.method == "error" }.compactMap {
            ($0.message?["params"] as? [String: Any]) ?? nil
        }
        #expect(errors.count > 1)
        #expect(errors.dropLast().allSatisfy { $0["willRetry"] as? Bool == true })
        #expect(errors.last?["willRetry"] as? Bool == false)
        let turn = try #require(lines.last { $0.method == "turn/completed" })
        let status = ((turn.message?["params"] as? [String: Any])?["turn"] as? [String: Any])?["status"] as? String
        #expect(status == "failed")
    }

    @Test("resume pages items newest first and the resumed thread answers from its history")
    func resume() throws {
        let lines = try CodexFixtures.lines("resume")
        let resume = try #require(lines.first { $0.method == "thread/resume" })
        #expect((resume.message?["params"] as? [String: Any])?["excludeTurns"] as? Bool == true)
        #expect(lines.filter { $0.method == "thread/items/list" }.count == 2)
        #expect(lines.contains { $0.method == "thread/turns/list" })
        let answers = lines.filter { $0.method == "item/completed" }.compactMap { line -> String? in
            let item = (line.message?["params"] as? [String: Any])?["item"] as? [String: Any]
            return item?["type"] as? String == "agentMessage" ? item?["text"] as? String : nil
        }
        #expect(answers.last?.lowercased().contains("pineapple") == true)
    }

    @Test("the catalog scenario has models, an account and both rate-limit windows")
    func catalog() throws {
        let results = try CodexFixtures.lines("catalog").filter { $0.direction == "in" }.compactMap {
            $0.message?["result"] as? [String: Any]
        }
        let models = try #require(results.compactMap { $0["data"] as? [[String: Any]] }.first)
        #expect(models.contains { $0["isDefault"] as? Bool == true })
        #expect(models.allSatisfy { $0["supportedReasoningEfforts"] is [[String: Any]] })
        let account = try #require(results.compactMap { $0["account"] as? [String: Any] }.first)
        #expect(account["planType"] is String)
        let limits = try #require(results.compactMap { $0["rateLimits"] as? [String: Any] }.first)
        let primary = try #require(limits["primary"] as? [String: Any])
        let secondary = try #require(limits["secondary"] as? [String: Any])
        #expect(primary["windowDurationMins"] as? Int == 300)
        #expect(secondary["windowDurationMins"] as? Int == 10080)
    }
}
