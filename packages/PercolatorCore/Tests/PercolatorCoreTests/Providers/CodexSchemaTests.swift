import Foundation
import PercolatorProtocol
@testable import PercolatorCore
import Testing

/// The pinned schema bundle (`Fixtures/codex/schema`, the tested `codex` version) knows every method, field and enum
/// value `CodexConnection` sends or reads, so a version bump shows the difference here before anything breaks.
@Suite(.timeLimit(.minutes(1))) struct CodexSchemaTests {
    /// The bundle, with `$ref`s (`#/definitions/v2/X`) resolved against it.
    struct Schema {
        let root: [String: Any]

        static func load() throws -> Schema {
            let url = CodexFixtures.directory.appending(path: "schema/codex_app_server_protocol.schemas.json")
            return Schema(root: try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]))
        }

        func resolve(_ node: Any?) -> [String: Any]? {
            guard var object = node as? [String: Any] else { return nil }
            var hops = 0
            while let ref = object["$ref"] as? String, hops < 16 {
                hops += 1
                var target: Any? = root
                for part in ref.dropFirst(2).split(separator: "/") { target = (target as? [String: Any])?[String(part)] }
                guard let resolved = target as? [String: Any] else { return nil }
                object = resolved
            }
            return object
        }

        func definition(_ name: String) throws -> [String: Any] {
            let definitions = try #require(root["definitions"] as? [String: Any])
            if let direct = definitions[name] as? [String: Any] { return direct }
            return try #require((definitions["v2"] as? [String: Any])?[name] as? [String: Any], "no definition \(name)")
        }

        /// The variants a node stands for: itself, and (recursively) its `oneOf`/`anyOf`/`allOf` members.
        func variants(_ node: Any?) -> [[String: Any]] {
            guard let object = resolve(node) else { return [] }
            var found = [object]
            for key in ["oneOf", "anyOf", "allOf"] {
                for member in object[key] as? [Any] ?? [] { found += variants(member) }
            }
            return found
        }

        /// The properties of every variant of `node`, merged (a field exists if any variant has it).
        func properties(_ node: Any?) -> [String: Any] {
            variants(node).reduce(into: [:]) { merged, variant in
                for (key, value) in variant["properties"] as? [String: Any] ?? [:] where merged[key] == nil { merged[key] = value }
            }
        }

        /// The string values any variant of `node` allows (`enum`).
        func enumValues(_ node: Any?) -> Set<String> {
            Set(variants(node).flatMap { $0["enum"] as? [String] ?? [] })
        }

        /// The values field `name` takes across every variant of `node` (a tagged union's `type`, say).
        func fieldValues(_ node: Any?, _ name: String) -> Set<String> {
            Set(variants(node).flatMap { enumValues(($0["properties"] as? [String: Any])?[name]) })
        }

        /// A schema of `true`: anything goes.
        static func isAny(_ node: Any?) -> Bool { (node as? Bool) == true }

        /// Whether `path` (field names) leads somewhere from `node`, through arrays' `items` too.
        func has(_ node: Any?, _ path: [String]) -> Bool {
            guard let first = path.first else { return Self.isAny(node) || resolve(node) != nil }
            if Self.isAny(node) { return true }
            var properties = properties(node)
            if properties.isEmpty {
                for variant in variants(node) { properties.merge(self.properties(variant["items"])) { current, _ in current } }
            }
            guard let next = properties[first] else { return false }
            return has(next, Array(path.dropFirst()))
        }

        /// The schema of a method's params in one of the bundle's method unions (`ClientRequest`, `ServerNotification`, …).
        func params(of method: String, in union: String) throws -> [String: Any]? {
            let variants = try #require(try definition(union)["oneOf"] as? [[String: Any]])
            let variant = try #require(variants.first { variant in
                (((variant["properties"] as? [String: Any])?["method"] as? [String: Any])?["enum"] as? [String])?.first == method
            }, "\(method) isn't in \(union)")
            return resolve((variant["properties"] as? [String: Any])?["params"])
        }

        /// Every key of the JSON `value` exists in `node`, recursively (arrays against their `items`); returns the paths
        /// that don't.
        func unknownFields(in value: JSONValue, against node: Any?, path: String = "") -> [String] {
            if Self.isAny(node) { return [] }
            switch value {
            case .object(let object):
                let properties = properties(node)
                return object.flatMap { key, child -> [String] in
                    guard let schema = properties[key] else { return ["\(path).\(key)"] }
                    return unknownFields(in: child, against: schema, path: "\(path).\(key)")
                }
            case .array(let items):
                let itemSchemas = variants(node).compactMap { $0["items"] }
                return items.flatMap { item in
                    itemSchemas.isEmpty ? [] : unknownFields(in: item, against: ["anyOf": itemSchemas], path: "\(path)[]")
                }
            default:
                return []
            }
        }
    }

    // MARK: Methods

    @Test func everyMethodSentOrReadIsInTheSchema() throws {
        let requests = try CodexFixtures.schemaMethods("ClientRequest")
        let clientNotifications = try CodexFixtures.schemaMethods("ClientNotification")
        let notifications = try CodexFixtures.schemaMethods("ServerNotification")
        let serverRequests = try CodexFixtures.schemaMethods("ServerRequest")
        #expect(CodexWire.sentRequests.subtracting(requests).isEmpty, "\(CodexWire.sentRequests.subtracting(requests))")
        #expect(CodexWire.sentNotifications.subtracting(clientNotifications).isEmpty)
        let read = CodexWire.handledNotifications.union(CodexWire.ignoredNotifications)
        #expect(read.subtracting(notifications).isEmpty, "\(read.subtracting(notifications))")
        #expect(CodexWire.handledNotifications.isDisjoint(with: CodexWire.ignoredNotifications))
        #expect(CodexWire.approvalRequests.subtracting(serverRequests).isEmpty)
    }

    // MARK: What the daemon sends

    /// One of each message the connection writes, with every optional field set.
    static func sentMessages() async throws -> [JSONValue] {
        var counter = 0
        let next: () async -> String = {
            counter += 1
            return "percolator-ctl-\(counter)"
        }
        let settings = AgentSettings(model: "gpt-6.1-sol", effort: "high", permissionMode: "read-only")
        var messages: [Data] = []
        for start in [ConversationStart.new(id: nil), .resume("01a193b7-e60f-78a3-8e1e-4affa8ca2d6e")] {
            for step in await CodexConnection().handshake(HandshakeContext(start, settings: settings, workspace: URL(fileURLWithPath: "/w")), newRequestID: next) {
                switch step {
                case .request(let request, _, _): messages.append(request.message)
                case let .fallback(first, otherwise, _): messages += [first.message, otherwise.message]
                case .notify(let data): messages.append(data)
                }
            }
        }
        var connection = CodexConnection()
        _ = connection.decode(line: Data(#"{"id":"percolator-ctl-2","result":{"thread":{"id":"th"}}}"#.utf8))
        _ = connection.decode(line: Data(#"{"method":"turn/started","params":{"threadId":"th","turn":{"id":"tu","items":[],"status":"inProgress"}}}"#.utf8))
        messages.append(connection.prompt(TurnRequest(text: "hi", settings: settings, requestID: "percolator-ctl-9")))
        let info = AttachmentInfo(id: AttachmentID(hashing: Data()), name: "a.png", kind: .image, mimeType: "image/png", size: 0)
        let image = ResolvedAttachment(number: 1, info: info, path: URL(fileURLWithPath: "/s/a.png"), image: .file(URL(fileURLWithPath: "/s/a.png")))
        messages.append(connection.prompt(TurnRequest(text: "[Image #1]", settings: settings, requestID: "percolator-ctl-10", attachments: [image])))
        messages.append(connection.interrupt())
        // The short-lived app-server's requests (`CodexHistory`), every optional field set.
        let thread = "01a193b7-e60f-78a3-8e1e-4affa8ca2d6e"
        messages += [
            CodexWire.request(id: "h-1", method: CodexWire.threadRead, params: CodexHistory.readParams(threadID: thread)),
            CodexWire.request(id: "h-2", method: CodexWire.threadItemsList, params: CodexHistory.itemsParams(threadID: thread, descending: true, cursor: "c")),
            CodexWire.request(id: "h-3", method: CodexWire.threadItemsList, params: CodexHistory.itemsParams(threadID: thread, descending: false, cursor: "c")),
            CodexWire.request(id: "h-4", method: CodexWire.threadTurnsList, params: CodexHistory.turnsParams(threadID: thread, cursor: "c")),
            CodexWire.request(id: "h-5", method: CodexWire.threadList, params: CodexHistory.threadListParams(cwds: ["/w", "/private/w"], cursor: "c")),
            CodexWire.request(id: "h-6", method: CodexWire.modelList, params: CodexHistory.modelListParams(cursor: "c")),
            // The account app-server's requests (`CodexAccountClient`).
            CodexWire.request(id: "a-1", method: CodexWire.accountRead, params: CodexAccountClient.readParams(refreshToken: true)),
            CodexWire.request(id: "a-2", method: CodexWire.accountRateLimitsRead, params: [:]),
            CodexWire.request(id: "a-3", method: CodexWire.accountLoginStart, params: CodexAccountClient.loginParams()),
            CodexWire.request(id: "a-4", method: CodexWire.accountLoginCancel, params: CodexAccountClient.cancelParams(loginID: "login-1")),
        ]
        return try messages.map { try JSONDecoder().decode(JSONValue.self, from: $0) }
    }

    @Test func everyFieldSentIsInItsParamsSchema() async throws {
        let schema = try Schema.load()
        let messages = try await Self.sentMessages()
        #expect(Set(messages.compactMap { $0["method"]?.stringValue }) == CodexWire.sentRequests.union(CodexWire.sentNotifications))
        for message in messages {
            let method = try #require(message["method"]?.stringValue)
            let keys = Set((message.objectValue ?? [:]).keys)
            #expect(keys.isSubset(of: ["id", "method", "params"]), "\(keys)")
            guard let params = message["params"] else { continue }
            let union = CodexWire.sentRequests.contains(method) ? "ClientRequest" : "ClientNotification"
            let unknown = schema.unknownFields(in: params, against: try schema.params(of: method, in: union))
            #expect(unknown.isEmpty, "\(method) sends \(unknown), not in the schema")
        }
    }

    /// The person reviews approvals on every request whose params have the field (the pinned schema has it on these three).
    @Test func everyThreadAndTurnRequestAsksThePersonToReviewApprovals() async throws {
        let schema = try Schema.load()
        let methods = [CodexWire.threadStart, CodexWire.threadResume, CodexWire.turnStart]
        for method in methods {
            #expect(schema.has(try schema.params(of: method, in: "ClientRequest"), ["approvalsReviewer"]), "\(method)")
        }
        let sent = try await Self.sentMessages().filter { methods.contains($0["method"]?.stringValue ?? "") }
        #expect(Set(sent.compactMap { $0["method"]?.stringValue }) == Set(methods))
        for message in sent {
            #expect(message["params"]?["approvalsReviewer"] == .string("user"), "\(message["method"] ?? .null)")
        }
    }

    @Test func everyValueSentIsOneTheSchemaAllows() throws {
        let schema = try Schema.load()
        let sandboxModes = schema.enumValues(try schema.definition("SandboxMode"))
        let policies = schema.enumValues(try schema.definition("AskForApproval"))
        let sandboxPolicyTypes = schema.fieldValues(try schema.definition("SandboxPolicy"), "type")
        for permissions in CodexPermissions.all {
            #expect(sandboxModes.contains(permissions.sandbox), "\(permissions.sandbox)")
            #expect(policies.contains(permissions.approvalPolicy), "\(permissions.approvalPolicy)")
            #expect(sandboxPolicyTypes.contains(permissions.sandboxPolicyType), "\(permissions.sandboxPolicyType)")
        }
        #expect(schema.enumValues(try schema.definition("ReasoningSummary")).contains("auto"))
        #expect(schema.enumValues(try schema.definition("ApprovalsReviewer")).contains(CodexWire.approvalsReviewer))
        #expect(schema.fieldValues(try schema.definition("UserInput"), "type").contains("text"))
        #expect(schema.fieldValues(try schema.definition("UserInput"), "type").contains("localImage"))
        // Sign-in: the login type sent, the account types read.
        #expect(schema.fieldValues(try schema.definition("LoginAccountParams"), "type").contains(CodexAccountClient.chatGPTLoginType))
        #expect(schema.fieldValues(try schema.definition("LoginAccountResponse"), "type").contains(CodexAccountClient.chatGPTLoginType))
        #expect(schema.fieldValues(try schema.definition("Account"), "type").isSuperset(of: [CodexAccountClient.chatGPTAccountType, "apiKey"]))
        // The approval answers.
        for (response, decision) in [("CommandExecutionRequestApprovalResponse", "CommandExecutionApprovalDecision"), ("FileChangeRequestApprovalResponse", "FileChangeApprovalDecision")] {
            #expect(schema.has(try schema.definition(response), ["decision"]))
            let decisions = schema.enumValues(try schema.definition(decision))
            #expect(decisions.isSuperset(of: ["accept", "decline"]), "\(decision): \(decisions)")
        }
        let answer = try JSONDecoder().decode(JSONValue.self, from: CodexConnection().respond(requestID: "codex-0", decision: .allow, input: .null))
        #expect(schema.unknownFields(in: answer, against: try schema.definition("JSONRPCResponse")).isEmpty)
        let refusal = try JSONDecoder().decode(JSONValue.self, from: CodexConnection().rejectUnsupported(requestID: "codex-0", message: "no"))
        #expect(schema.unknownFields(in: refusal, against: try schema.definition("JSONRPCError")).isEmpty)
    }

    // MARK: What the daemon reads

    /// The fields `CodexConnection` reads from each notification's params.
    static let notificationFields: [String: [[String]]] = [
        "warning": [["message"]],
        "guardianWarning": [["message"]],
        "configWarning": [["summary"], ["details"]],
        "deprecationNotice": [["summary"], ["details"]],
        "turn/started": [["threadId"], ["turn", "id"]],
        "turn/completed": [["turn", "id"], ["turn", "status"], ["turn", "error", "message"], ["turn", "error", "codexErrorInfo"], ["turn", "durationMs"]],
        "item/started": [["item"], ["item", "id"], ["item", "type"]],
        "item/completed": [["item"], ["item", "id"], ["item", "type"], ["completedAtMs"]],
        "item/agentMessage/delta": [["itemId"], ["delta"]],
        "item/reasoning/summaryTextDelta": [["itemId"], ["delta"]],
        "item/reasoning/summaryPartAdded": [["itemId"], ["summaryIndex"]],
        "thread/tokenUsage/updated": [["tokenUsage", "last", "totalTokens"], ["tokenUsage", "modelContextWindow"]],
        "account/rateLimits/updated": [
            ["rateLimits", "primary", "usedPercent"], ["rateLimits", "primary", "windowDurationMins"], ["rateLimits", "primary", "resetsAt"],
            ["rateLimits", "secondary", "usedPercent"], ["rateLimits", "secondary", "windowDurationMins"], ["rateLimits", "secondary", "resetsAt"],
            ["rateLimits", "rateLimitReachedType"],
        ],
        "error": [["error", "message"], ["error", "codexErrorInfo"], ["willRetry"]],
        "serverRequest/resolved": [["requestId"]],
        "account/login/completed": [["success"], ["error"], ["loginId"]],
    ]

    /// The fields read from each server request's params.
    static let requestFields: [String: [[String]]] = [
        CodexWire.commandApproval: [["itemId"], ["command"], ["cwd"], ["reason"], ["commandActions", "command"]],
        CodexWire.fileChangeApproval: [["itemId"], ["reason"], ["grantRoot"]],
    ]

    /// The fields read from each answer.
    static let responseFields: [String: [[String]]] = [
        "ThreadStartResponse": [
            ["thread", "id"], ["thread", "model"], ["thread", "reasoningEffort"], ["thread", "cwd"], ["model"], ["reasoningEffort"],
            ["approvalPolicy"], ["sandbox", "type"], ["cwd"],
        ],
        "ThreadResumeResponse": [["thread", "id"], ["model"], ["reasoningEffort"], ["approvalPolicy"], ["sandbox", "type"], ["cwd"]],
        "TurnStartResponse": [["turn", "id"]],
        // `CodexHistory`'s reads.
        "ThreadReadResponse": [["thread", "id"], ["thread", "model"], ["thread", "reasoningEffort"], ["thread", "cwd"]],
        "ThreadItemsListResponse": [
            ["data", "turnId"], ["data", "item"], ["data", "startedAtMs"], ["data", "completedAtMs"], ["nextCursor"], ["backwardsCursor"],
        ],
        "ThreadTurnsListResponse": [
            ["data", "id"], ["data", "status"], ["data", "durationMs"], ["data", "completedAt"], ["data", "error", "message"], ["nextCursor"],
        ],
        "ThreadListResponse": [["data", "id"], ["data", "createdAt"], ["nextCursor"]],
        "ModelListResponse": [
            ["data", "id"], ["data", "model"], ["data", "displayName"], ["data", "description"], ["data", "hidden"], ["data", "isDefault"],
            ["data", "supportedReasoningEfforts", "reasoningEffort"], ["nextCursor"],
        ],
        // `CodexAccountClient`'s reads.
        "GetAccountResponse": [["account", "type"], ["account", "email"], ["account", "planType"]],
        "LoginAccountResponse": [["type"], ["authUrl"], ["loginId"]],
        "GetAccountRateLimitsResponse": [
            ["rateLimits", "primary", "usedPercent"], ["rateLimits", "primary", "windowDurationMins"], ["rateLimits", "primary", "resetsAt"],
            ["rateLimits", "secondary", "usedPercent"], ["rateLimits", "secondary", "windowDurationMins"], ["rateLimits", "secondary", "resetsAt"],
            ["rateLimitsByLimitId"],
        ],
        "JSONRPCErrorError": [["message"]],
    ]

    /// The fields read from each item type (`CodexItemMapper`).
    static let itemFields: [String: [[String]]] = [
        "agentMessage": [["text"]],
        "reasoning": [["summary"], ["content"]],
        "userMessage": [["content", "type"], ["content", "text"]],
        "commandExecution": [["command"], ["cwd"], ["commandActions", "command"], ["status"], ["aggregatedOutput"], ["exitCode"]],
        "fileChange": [["changes", "path"], ["changes", "kind", "type"], ["changes", "kind", "move_path"], ["changes", "diff"], ["status"]],
        "mcpToolCall": [["server"], ["tool"], ["arguments"], ["status"], ["result", "content"], ["error", "message"]],
        "webSearch": [["query"], ["action"]],
        "imageView": [["path"]],
    ]

    @Test func everyFieldReadIsInTheSchema() throws {
        let schema = try Schema.load()
        #expect(Set(Self.notificationFields.keys) == CodexWire.handledNotifications)
        for (method, paths) in Self.notificationFields {
            let params = try schema.params(of: method, in: "ServerNotification")
            for path in paths { #expect(schema.has(params, path), "\(method) has no \(path.joined(separator: "."))") }
        }
        for (method, paths) in Self.requestFields {
            let params = try schema.params(of: method, in: "ServerRequest")
            for path in paths { #expect(schema.has(params, path), "\(method) has no \(path.joined(separator: "."))") }
        }
        for (name, paths) in Self.responseFields {
            let definition = try schema.definition(name)
            for path in paths { #expect(schema.has(definition, path), "\(name) has no \(path.joined(separator: "."))") }
        }
        let items = schema.variants(try schema.definition("ThreadItem"))
        #expect(Set(Self.itemFields.keys) == CodexItemMapper.toolTypes.union(CodexItemMapper.textTypes))
        for (type, paths) in Self.itemFields {
            let variant = try #require(items.first { schema.enumValues(($0["properties"] as? [String: Any])?["type"]) == [type] }, "no \(type) item")
            for path in paths { #expect(schema.has(variant, path), "\(type) has no \(path.joined(separator: "."))") }
        }
    }

    @Test func everyEnumValueReadIsInTheSchema() throws {
        let schema = try Schema.load()
        #expect(schema.enumValues(try schema.definition("TurnStatus")).isSuperset(of: ["completed", "interrupted", "failed"]))
        let errorInfo = try schema.definition("CodexErrorInfo")
        #expect(schema.enumValues(errorInfo).isSuperset(of: ["unauthorized", "usageLimitExceeded", "rateLimitExceeded"]))
        // The 401 is read from any variant's `httpStatusCode`; the two the auth-failure recording shows have one.
        for variant in ["httpConnectionFailed", "responseStreamDisconnected"] {
            #expect(schema.has(errorInfo, [variant, "httpStatusCode"]), "\(variant)")
        }
        let commandStatus = schema.enumValues(try schema.definition("CommandExecutionStatus"))
        #expect(commandStatus.isSuperset(of: ["completed", "failed", "declined"]), "\(commandStatus)")
        #expect(schema.fieldValues(try schema.definition("PatchChangeKind"), "type") == ["add", "delete", "update"])
    }

    @Test func theSchemaHelperFindsMissingFields() throws {
        let schema = try Schema.load()
        let params = try schema.params(of: "turn/interrupt", in: "ClientRequest")
        #expect(schema.has(params, ["turnId"]))
        #expect(!schema.has(params, ["turn"]))
        #expect(schema.unknownFields(in: .object(["threadId": .string("t"), "bogus": .bool(true)]), against: params) == [".bogus"])
    }
}
