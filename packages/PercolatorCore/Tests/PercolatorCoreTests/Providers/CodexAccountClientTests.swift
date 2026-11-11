import Foundation
import PercolatorProtocol
@testable import PercolatorCore
import Synchronization
import Testing

/// `CodexAccountClient` and `CodexAppServer`'s notification hook against `FakeCodex`: the account reads, the sign-in
/// start/cancel requests, defensive decoding of what Codex answers, and the order and scope of hook delivery.
@Suite(.timeLimit(.minutes(1))) struct CodexAccountClientTests {
    struct Rig {
        let temp: TempDir
        let fake: FakeCodex
        let registry = ProcessGroupRegistry()

        init() throws {
            temp = try TempDir()
            fake = try FakeCodex.make(in: temp.url)
        }

        var configuration: ProcessConfiguration {
            ProcessConfiguration(
                executable: fake.executable, arguments: ["app-server", "--listen", "stdio://"], environment: fake.environment,
                currentDirectory: temp.url
            )
        }

        /// One launch: the handshake, then each `(method, answer)` request answered in order.
        func queue(_ requests: [(String, String)]) throws {
            try fake.enqueue(try CodexRecorded.preamble() + requests.flatMap { ["#request \($0.0)", $0.1] })
        }

        func queue(_ method: String, result: JSONValue) throws {
            try queue([(method, CodexRecorded.answer(method, result))])
        }

        func queue(_ method: String, error message: String) throws {
            try queue([(method, CodexRecorded.refusal(method, message))])
        }

        /// Runs `body` on a client over a fresh app-server (nil when it can't start). No test here is about the request
        /// timeout, so it lies beyond the time limit: a slow launch under load ends at `.timeLimit`, never as a nil (#501).
        func withClient<T: Sendable>(
            onNotification: CodexAppServer.NotificationHook? = nil, _ body: @Sendable (CodexAccountClient, CodexAppServer) async -> T
        ) async -> T? {
            await CodexAppServer.run(configuration, timeout: TestTiming.beyondTheTimeLimit, registry: registry, onNotification: onNotification) { server in
                await body(CodexAccountClient(server: server), server)
            }
        }

        func requests(_ method: String) -> [JSONValue] {
            fake.stdinMessages().filter { $0["method"] == .string(method) }.compactMap { $0["params"] }
        }

        /// The refusal of the server request `srv-1` is written by the reader task and logged only when the fake reads it, so a
        /// test that closes the client first can kill the fake before that (#337): wait for it while the server is open.
        func refusalLogged() async {
            let line = try? await fake.waitForStdinLine(containing: "srv-1")
            #expect(line != nil, "the fake never logged the refusal of srv-1")
        }

        func expectEveryLaunchGone() {
            for index in fake.launchPIDs().indices { #expect(fake.launchHasExited(index), "launch \(index) still runs") }
            #expect(registry.live.isEmpty)
        }
    }

    static func object(_ json: String) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))
    }

    /// Runs `body`, returning the failure it threw (nil when it didn't throw).
    static func failure(_ body: () async throws(ProviderFailure) -> some Any) async -> ProviderFailure? {
        do {
            _ = try await body()
            return nil
        } catch {
            return error
        }
    }

    // MARK: account/read

    @Test(.timeLimit(.minutes(1)))
    func aChatGPTAccountReadsAsSignedInWithItsEmailAndPlan() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        try rig.queue("account/read", result: try Self.object(
            #"{"account":{"type":"chatgpt","email":"user@example.com","planType":"plus"},"requiresOpenaiAuth":true}"#
        ))
        let info = await rig.withClient { client, _ in try? await client.read() }
        #expect(info == .some(.signedIn(email: "user@example.com", planType: "plus")))
        #expect(rig.requests("account/read") == [.object(["refreshToken": .bool(false)])])
        rig.expectEveryLaunchGone()
    }

    @Test(.timeLimit(.minutes(1)))
    func refreshTokenIsSentWhenAsked() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        try rig.queue("account/read", result: try Self.object(#"{"account":null,"requiresOpenaiAuth":true}"#))
        _ = await rig.withClient { client, _ in try? await client.read(refreshToken: true) }
        #expect(rig.requests("account/read") == [.object(["refreshToken": .bool(true)])])
    }

    @Test(.timeLimit(.minutes(1)))
    func aNullAccountOrNoAccountKeyReadsAsSignedOut() async throws {
        for json in [#"{"account":null,"requiresOpenaiAuth":true}"#, #"{"requiresOpenaiAuth":true}"#] {
            let rig = try Rig()
            defer { rig.temp.remove() }
            try rig.queue("account/read", result: try Self.object(json))
            let info = await rig.withClient { client, _ in try? await client.read() }
            #expect(info == .some(.signedOut), "\(json)")
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func anApiKeyBedrockOrUnknownAccountIsSignedInWithoutAnEmail() async throws {
        for json in [
            #"{"account":{"type":"apiKey"},"requiresOpenaiAuth":false}"#,
            #"{"account":{"type":"amazonBedrock","usesCodexManagedCredentials":true},"requiresOpenaiAuth":false}"#,
            #"{"account":{"type":"gcp"},"requiresOpenaiAuth":false}"#,
            #"{"account":{"type":"someFutureKind","email":"ignored@example.com","planType":"pro"},"requiresOpenaiAuth":false}"#,
        ] {
            let rig = try Rig()
            defer { rig.temp.remove() }
            try rig.queue("account/read", result: try Self.object(json))
            let info = await rig.withClient { client, _ in try? await client.read() }
            #expect(info == .some(.signedIn(email: nil, planType: nil)), "\(json)")
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func aChatGPTAccountMissingFieldsStaysSignedInWithWhatItHas() async throws {
        let cases: [(String, CodexAccountInfo)] = [
            (#"{"account":{"type":"chatgpt","email":null,"planType":"free"}}"#, .signedIn(email: nil, planType: "free")),
            (#"{"account":{"type":"chatgpt"}}"#, .signedIn(email: nil, planType: nil)),
            (#"{"account":{"type":"chatgpt","email":42,"planType":["x"]}}"#, .signedIn(email: nil, planType: nil)),
            (#"{"account":{"type":"chatgpt","email":"","planType":"plus"}}"#, .signedIn(email: nil, planType: "plus")),
        ]
        for (json, expected) in cases {
            let rig = try Rig()
            defer { rig.temp.remove() }
            try rig.queue("account/read", result: try Self.object(json))
            let info = await rig.withClient { client, _ in try? await client.read() }
            #expect(info == .some(expected), "\(json)")
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func anUnreadableAccountAnswerFails() async throws {
        for json in [#""nope""#, "null", "[]", #"{"account":5}"#, #"{"account":"chatgpt"}"#, #"{"account":{}}"#, #"{"account":{"type":7}}"#] {
            let rig = try Rig()
            defer { rig.temp.remove() }
            try rig.queue("account/read", result: try Self.object(json))
            let failure = await rig.withClient { client, _ in await Self.failure { () async throws(ProviderFailure) in try await client.read() } }
            let reason = try #require(failure ?? nil, "\(json) should fail")
            #expect(reason.message.contains("account"), "\(reason.message)")
            #expect(!reason.refused)
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func anErrorAnswerFailsAsRefusedWithCodexsMessage() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        try rig.queue("account/read", error: "auth storage is locked")
        let failure = await rig.withClient { client, _ in await Self.failure { () async throws(ProviderFailure) in try await client.read() } }
        let reason = try #require(failure ?? nil)
        #expect(reason.message == "auth storage is locked")
        #expect(reason.refused)
    }

    @Test(.timeLimit(.minutes(1)))
    func aServerThatExitsMidRequestFailsTheRead() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        try rig.fake.enqueue(try CodexRecorded.preamble() + ["#request account/read", "#exit 3"])
        let outcome = await rig.withClient { client, server -> (ProviderFailure?, Bool) in
            let failure = await Self.failure { () async throws(ProviderFailure) in try await client.read() }
            return (failure, server.hasExited)
        }
        #expect(outcome?.0 != nil)
        // The output ended before the pending read failed, so the failure is seen as the exit it was.
        #expect(outcome?.1 == true)
        rig.expectEveryLaunchGone()
    }

    // MARK: account/rateLimits/read

    static let recordedLimits = #"""
    {"ordinaryUsageAllowed":true,"rateLimits":{"limitId":"codex","primary":{"usedPercent":4,"windowDurationMins":300,"resetsAt":1793497394},"secondary":{"usedPercent":2,"windowDurationMins":10080,"resetsAt":1794001235},"planType":"plus","rateLimitReachedType":null}}
    """#

    @Test(.timeLimit(.minutes(1)))
    func rateLimitsMapToTheFiveHourAndWeeklyWindows() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        try rig.queue("account/rateLimits/read", result: try Self.object(Self.recordedLimits))
        let limits = await rig.withClient { client, _ in try? await client.rateLimits() }
        #expect(limits == .some(CodexRateLimits(
            fiveHour: UsageWindow(utilization: 0.04, resetsAt: Date(timeIntervalSince1970: 1_793_497_394), durationMinutes: 300),
            sevenDay: UsageWindow(utilization: 0.02, resetsAt: Date(timeIntervalSince1970: 1_794_001_235), durationMinutes: 10_080)
        )))
        #expect(rig.requests("account/rateLimits/read") == [.object([:])])
    }

    @Test(.timeLimit(.minutes(1)))
    func aLoneWeeklyWindowIsTheWeeklyOneWhicheverSlotItCameIn() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        try rig.queue("account/rateLimits/read", result: try Self.object(
            #"{"rateLimits":{"primary":{"usedPercent":50,"windowDurationMins":10080,"resetsAt":1794001235},"secondary":null}}"#
        ))
        let limits = await rig.withClient { client, _ in try? await client.rateLimits() }
        #expect(limits??.fiveHour == nil)
        #expect(limits??.sevenDay == UsageWindow(utilization: 0.5, resetsAt: Date(timeIntervalSince1970: 1_794_001_235), durationMinutes: 10_080))
    }

    @Test(.timeLimit(.minutes(1)))
    func rateLimitsFallBackToTheCodexBucketAndClampUsage() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        try rig.queue("account/rateLimits/read", result: try Self.object(
            #"{"rateLimits":null,"rateLimitsByLimitId":{"other":{"primary":{"usedPercent":1}},"codex":{"primary":{"usedPercent":250},"secondary":{"usedPercent":-5}}}}"#
        ))
        let limits = await rig.withClient { client, _ in try? await client.rateLimits() }
        #expect(limits??.fiveHour == UsageWindow(utilization: 1, resetsAt: nil, durationMinutes: 300))
        #expect(limits??.sevenDay == UsageWindow(utilization: 0, resetsAt: nil, durationMinutes: 10_080))
    }

    @Test(.timeLimit(.minutes(1)))
    func rateLimitsWithNoWindowsAreEmptyAndAnUnreadableAnswerFails() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        try rig.queue("account/rateLimits/read", result: try Self.object(#"{"rateLimits":{"primary":null,"secondary":{"usedPercent":"lots"}}}"#))
        let limits = await rig.withClient { client, _ in try? await client.rateLimits() }
        #expect(limits == .some(CodexRateLimits(fiveHour: nil, sevenDay: nil)))

        // A `rateLimits` object with no readable window is the answer: the `codex` bucket is read only when
        // `rateLimits` is absent or not an object.
        let noFallback = try Rig()
        defer { noFallback.temp.remove() }
        try noFallback.queue("account/rateLimits/read", result: try Self.object(
            #"{"rateLimits":{"primary":null,"secondary":null},"rateLimitsByLimitId":{"codex":{"primary":{"usedPercent":40,"windowDurationMins":300}}}}"#
        ))
        let empty = await noFallback.withClient { client, _ in try? await client.rateLimits() }
        #expect(empty == .some(CodexRateLimits(fiveHour: nil, sevenDay: nil)))

        let bad = try Rig()
        defer { bad.temp.remove() }
        try bad.queue("account/rateLimits/read", result: .string("nope"))
        let failure = await bad.withClient { client, _ in await Self.failure { () async throws(ProviderFailure) in try await client.rateLimits() } }
        #expect(try #require(failure ?? nil).message.contains("usage"))

        let refused = try Rig()
        defer { refused.temp.remove() }
        try refused.queue("account/rateLimits/read", error: "not signed in")
        let refusal = await refused.withClient { client, _ in await Self.failure { () async throws(ProviderFailure) in try await client.rateLimits() } }
        #expect(try #require(refusal ?? nil).message == "not signed in")
    }

    // MARK: account/login

    @Test(.timeLimit(.minutes(1)))
    func startingAChatGPTLoginReturnsTheAuthURLAndLoginID() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        try rig.queue("account/login/start", result: try Self.object(
            #"{"type":"chatgpt","authUrl":"https://auth.openai.com/oauth/authorize?x=1","loginId":"login-7"}"#
        ))
        let start = await rig.withClient { client, _ in try? await client.startChatGPTLogin() }
        #expect(start == .some(CodexLoginStart(authURL: "https://auth.openai.com/oauth/authorize?x=1", loginID: "login-7")))
        #expect(rig.requests("account/login/start") == [.object(["type": .string("chatgpt")])])
        rig.expectEveryLaunchGone()
    }

    @Test(.timeLimit(.minutes(1)))
    func anUnusableLoginAnswerFails() async throws {
        for json in [
            #"{"type":"apiKey"}"#, #"{"type":"chatgpt","authUrl":"https://a.example/x"}"#, #"{"type":"chatgpt","loginId":"l"}"#,
            #"{"type":"chatgpt","authUrl":"","loginId":"l"}"#, #"{"type":"chatgpt","authUrl":"https://a.example/x","loginId":""}"#,
            #"{"type":"chatgpt","authUrl":"file:///etc/passwd","loginId":"l"}"#, #"{"type":"chatgpt","authUrl":"not a url","loginId":"l"}"#,
            #"{"type":"chatgptDeviceCode","loginId":"l","userCode":"ABCD","verificationUrl":"https://a.example/d"}"#, #""x""#,
        ] {
            let rig = try Rig()
            defer { rig.temp.remove() }
            try rig.queue("account/login/start", result: try Self.object(json))
            let failure = await rig.withClient { client, _ in await Self.failure { () async throws(ProviderFailure) in try await client.startChatGPTLogin() } }
            let reason = try #require(failure ?? nil, "\(json) should fail")
            #expect(reason.message.contains("sign-in"), "\(reason.message)")
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func aRefusedLoginStartKeepsCodexsMessage() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        try rig.queue("account/login/start", error: "login already in progress")
        let failure = await rig.withClient { client, _ in await Self.failure { () async throws(ProviderFailure) in try await client.startChatGPTLogin() } }
        let reason = try #require(failure ?? nil)
        #expect(reason.message == "login already in progress")
        #expect(reason.refused)
    }

    @Test(.timeLimit(.minutes(1)))
    func cancellingALoginSendsItsLoginID() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        try rig.queue("account/login/cancel", result: try Self.object(#"{"status":"canceled"}"#))
        let failure = await rig.withClient { client, _ in await Self.failure { () async throws(ProviderFailure) in try await client.cancelLogin(loginID: "login-7") } }
        #expect(failure == .some(nil))
        #expect(rig.requests("account/login/cancel") == [.object(["loginId": .string("login-7")])])

        let refused = try Rig()
        defer { refused.temp.remove() }
        try refused.queue("account/login/cancel", error: "no such login")
        let refusal = await refused.withClient { client, _ in await Self.failure { () async throws(ProviderFailure) in try await client.cancelLogin(loginID: "x") } }
        #expect(try #require(refusal ?? nil).message == "no such login")
    }

    // MARK: Notification hook

    /// A launch: handshake, the notifications and a server request around one `account/read` served after them.
    static func noisyLaunch() throws -> [String] {
        try CodexRecorded.preamble() + [
            #"{"method":"account/login/completed","params":{"success":true,"error":null,"loginId":"login-7"}}"#,
            #"{"id":"srv-1","method":"item/commandExecution/requestApproval","params":{"itemId":"i"}}"#,
            #"{"method":"skills/changed"}"#,
            #"{"method":"thread/tokenUsage/updated","params":{"tokenUsage":{"last":{"totalTokens":1234}}}}"#,
            #"{"id":null,"method":"account/updated","params":{"authMode":"chatgpt"}}"#,
            "#serve account/read acc",
        ]
    }

    static let signedOutAnswer = CodexRecorded.served(.object(["account": .null, "requiresOpenaiAuth": .bool(true)]))

    @Test(.timeLimit(.minutes(1)))
    func theHookReceivesEveryNotificationInOrderAndNothingElse() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        try rig.fake.enqueue(try Self.noisyLaunch())
        try rig.fake.answer("acc", with: Self.signedOutAnswer)
        let seen = Mutex<[String]>([])
        let params = Mutex<[JSONValue]>([])
        let hook: CodexAppServer.NotificationHook = { method, value in
            seen.withLock { $0.append(method) }
            params.withLock { $0.append(value) }
        }
        let info = await rig.withClient(onNotification: hook) { client, _ in
            let info = try? await client.read()
            await rig.refusalLogged()
            return info
        }
        #expect(info == .some(.signedOut), "the request after the notifications is answered")
        #expect(seen.withLock { $0 } == ["account/login/completed", "skills/changed", "thread/tokenUsage/updated", "account/updated"])
        let delivered = params.withLock { $0 }
        #expect(delivered.first == .object(["success": .bool(true), "error": .null, "loginId": .string("login-7")]))
        #expect(delivered[1] == .null, "a notification without params delivers .null")
        // The server request was refused as ever.
        let refusal = rig.fake.stdinMessages().first { $0["id"] == .string("srv-1") }
        #expect(refusal?["error"]?["code"]?.intValue == CodexWire.methodNotFound)
    }

    @Test(.timeLimit(.minutes(1)))
    func withoutAHookNothingChanges() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        try rig.fake.enqueue(try Self.noisyLaunch())
        try rig.fake.answer("acc", with: Self.signedOutAnswer)
        let outcome = await rig.withClient { client, server -> (CodexAccountInfo?, Int?) in
            let info = try? await client.read()
            await rig.refusalLogged()
            return (info, server.lastContextTokens)
        }
        #expect(outcome?.0 == .signedOut)
        #expect(outcome?.1 == 1234, "token usage is still kept")
        let refusal = rig.fake.stdinMessages().first { $0["id"] == .string("srv-1") }
        #expect(refusal?["error"]?["code"]?.intValue == CodexWire.methodNotFound)
        rig.expectEveryLaunchGone()
    }

    @Test(.timeLimit(.minutes(1)))
    func theHookDoesNotStopTokenUsageBeingKept() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        try rig.fake.enqueue(try Self.noisyLaunch())
        try rig.fake.answer("acc", with: Self.signedOutAnswer)
        let hook: CodexAppServer.NotificationHook = { _, _ in }
        let tokens = await rig.withClient(onNotification: hook) { client, server -> Int? in
            _ = try? await client.read()
            return server.lastContextTokens
        }
        #expect(tokens == .some(1234))
    }

    @Test(.timeLimit(.minutes(1)))
    func openTakesTheHookTooAndTheCallerClosesIt() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        try rig.fake.enqueue(try Self.noisyLaunch())
        try rig.fake.answer("acc", with: Self.signedOutAnswer)
        let seen = Mutex<[String]>([])
        let server = try #require(await CodexAppServer.open(
            rig.configuration, timeout: TestTiming.beyondTheTimeLimit, registry: rig.registry, onNotification: { method, _ in seen.withLock { $0.append(method) } }
        ))
        _ = try? await CodexAccountClient(server: server).read()
        await server.close()
        #expect(seen.withLock { $0.first } == "account/login/completed")
        rig.expectEveryLaunchGone()
    }
}
