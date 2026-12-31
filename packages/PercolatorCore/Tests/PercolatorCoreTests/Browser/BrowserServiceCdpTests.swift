import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// `BrowserService.cdp` (#318): an agent's CDP call on a session tab: method allowlist and params cap before anything,
/// agent origin, the host's answer and CDP error passthrough.
@Suite(.timeLimit(.minutes(1))) struct BrowserServiceCdpTests {
    typealias Rig = BrowserServiceTests.Rig

    static func evaluate(_ expression: String) -> JSONValue {
        .object(["expression": .string(expression), "returnByValue": .bool(true)])
    }

    func withRig(_ body: (Rig) async throws -> Void) async throws {
        let rig = try await Rig.make()
        do {
            try await body(rig)
        } catch {
            await rig.teardown()
            throw error
        }
        await rig.teardown()
    }

    func expectCode(
        _ code: ProtocolError.Code, containing text: String? = nil, sourceLocation: SourceLocation = #_sourceLocation,
        _ body: () async throws -> Void
    ) async {
        do {
            try await body()
            Issue.record("expected \(code)", sourceLocation: sourceLocation)
        } catch let error as ProtocolError {
            #expect(error.code == code, "\(error.message)", sourceLocation: sourceLocation)
            if let text { #expect(error.message.contains(text), "\(error.message)", sourceLocation: sourceLocation) }
        } catch {
            Issue.record("expected ProtocolError \(code), got \(error)", sourceLocation: sourceLocation)
        }
    }

    @Test func anAllowedCallReachesTheHostAsTheAgentAndAnswersItsResult() async throws {
        try await withRig { rig in
            rig.fake.reply(for: BrowserHostOp.cdp, ok: true, result: ["m": #"{"result":{"result":{"type":"number","value":2}}}"#])
            let answer = try await rig.service.cdp(BrowserCdpParams(tabID: rig.tab, method: "Runtime.evaluate", params: Self.evaluate("1+1")))
            #expect(answer == BrowserCdpResult(result: .object(["result": .object(["type": .string("number"), "value": .number(2)])])))
            #expect(rig.fake.requests(op: BrowserHostOp.tabCreate).first?.args["origin"] == "agent")
            let sent = try #require(rig.fake.requests(op: BrowserHostOp.cdp).first)
            #expect(sent.tab == rig.tab.local)
            #expect(sent.args["m"] == #"{"method":"Runtime.evaluate","params":{"expression":"1+1","returnByValue":true}}"#)
            #expect(sent.args["site"] == nil, "no approvals wired: no site for the host to check (#537)")
            #expect(await rig.tabNow()?.agentActive == true)
        }
    }

    @Test func aCallWithoutParamsSendsNone() async throws {
        try await withRig { rig in
            rig.fake.reply(for: BrowserHostOp.cdp, ok: true, result: ["m": #"{"result":{}}"#])
            _ = try await rig.service.cdp(BrowserCdpParams(tabID: rig.tab, method: "Page.getLayoutMetrics"))
            #expect(rig.fake.requests(op: BrowserHostOp.cdp).first?.args["m"] == #"{"method":"Page.getLayoutMetrics"}"#)
        }
    }

    @Test func aCdpErrorIsTheAnswerNotAFailure() async throws {
        try await withRig { rig in
            rig.fake.reply(for: BrowserHostOp.cdp, ok: true, result: ["m": #"{"error":{"code":-32000,"message":"rate limited"}}"#])
            let answer = try await rig.service.cdp(BrowserCdpParams(tabID: rig.tab, method: "Runtime.evaluate", params: Self.evaluate("1")))
            #expect(answer == BrowserCdpResult(error: BrowserCdpError(code: -32000, message: "rate limited")))
        }
    }

    @Test func aMissingOrUndecodableHostAnswerIsAnInternalError() async throws {
        try await withRig { rig in
            rig.fake.reply(for: BrowserHostOp.cdp, ok: true, result: ["m": "not json"])
            await expectCode(.internalError) { _ = try await rig.service.cdp(BrowserCdpParams(tabID: rig.tab, method: "Page.getLayoutMetrics")) }
            rig.fake.reply(for: BrowserHostOp.cdp, ok: true, result: [:])
            await expectCode(.internalError) { _ = try await rig.service.cdp(BrowserCdpParams(tabID: rig.tab, method: "Page.getLayoutMetrics")) }
        }
    }

    @Test func everyAllowedMethodReachesTheHost() async throws {
        #expect(BrowserCdpPolicy.allowedMethods == [
            "Runtime.evaluate", "Runtime.callFunctionOn", "Page.captureScreenshot", "Page.getLayoutMetrics",
            "Input.dispatchMouseEvent", "Input.dispatchKeyEvent", "Input.insertText",
        ])
        try await withRig { rig in
            rig.fake.reply(for: BrowserHostOp.cdp, ok: true, result: ["m": #"{"result":{}}"#])
            for method in BrowserCdpPolicy.allowedMethods.sorted() {
                _ = try await rig.service.cdp(BrowserCdpParams(tabID: rig.tab, method: method))
            }
            #expect(rig.fake.requests(op: BrowserHostOp.cdp).count == BrowserCdpPolicy.allowedMethods.count)
        }
    }

    @Test(arguments: ["Page.navigate", "Network.getCookies", "Browser.close", "Target.createTarget", "Runtime.evaluateX", "DOM.setFileInputFiles"])
    func aMethodOffTheAllowlistIsRefusedNamingItBeforeTheHost(method: String) async throws {
        try await withRig { rig in
            await expectCode(.invalidRequest, containing: method) { _ = try await rig.service.cdp(BrowserCdpParams(tabID: rig.tab, method: method)) }
            #expect(rig.fake.launchCount == 0)
            #expect(await rig.tabNow()?.agentActive == nil)
        }
    }

    /// Another world holds Percolator's own scripts (#1707): context ids are small numbers an agent can guess.
    @Test(arguments: ["Runtime.evaluate", "Runtime.callFunctionOn"], ["contextId", "uniqueContextId", "executionContextId"])
    func aCallNamingAJavaScriptContextIsRefusedBeforeTheHost(method: String, key: String) async throws {
        try await withRig { rig in
            for value in [JSONValue.number(2), .string("2"), .null] {
                await expectCode(.invalidRequest, containing: key) {
                    _ = try await rig.service.cdp(BrowserCdpParams(tabID: rig.tab, method: method, params: .object(["expression": .string("1"), key: value])))
                }
            }
            #expect(rig.fake.launchCount == 0)
            #expect(await rig.tabNow()?.agentActive == nil)
        }
    }

    @Test func oversizeOrNonObjectParamsAreRefusedBeforeTheHost() async throws {
        try await withRig { rig in
            let big = Self.evaluate(String(repeating: "x", count: BrowserCdpParams.maxParamsBytes))
            await expectCode(.invalidRequest) { _ = try await rig.service.cdp(BrowserCdpParams(tabID: rig.tab, method: "Runtime.evaluate", params: big)) }
            await expectCode(.invalidRequest) {
                _ = try await rig.service.cdp(BrowserCdpParams(tabID: rig.tab, method: "Runtime.evaluate", params: .array([])))
            }
            #expect(rig.fake.launchCount == 0)
        }
    }

    @Test func anUnknownOrArchivedTabIsRefused() async throws {
        try await withRig { rig in
            await expectCode(.notFound) {
                _ = try await rig.service.cdp(BrowserCdpParams(tabID: BrowserTabID(host: BrowserServiceTests.host, local: "ghost"), method: "Page.getLayoutMetrics"))
            }
            try await rig.store.updateSession(rig.session.id) { $0.status = .archived }
            await expectCode(.invalidRequest) { _ = try await rig.service.cdp(BrowserCdpParams(tabID: rig.tab, method: "Page.getLayoutMetrics")) }
            #expect(rig.fake.requests(op: BrowserHostOp.cdp).isEmpty)
        }
    }

    // MARK: Pacing, takeover, lifecycle

    static let empty = #"{"result":{}}"#

    func withPacedRig(_ body: (Rig, ManualClock) async throws -> Void) async throws {
        let clock = ManualClock()
        let rig = try await Rig.make(clock: clock)
        rig.fake.reply(for: BrowserHostOp.cdp, ok: true, result: ["m": Self.empty])
        do {
            try await body(rig, clock)
        } catch {
            await rig.teardown()
            throw error
        }
        await rig.teardown()
    }

    static func call(_ tab: BrowserTabID, _ expression: String) -> BrowserCdpParams {
        BrowserCdpParams(tabID: tab, method: "Runtime.evaluate", params: evaluate(expression))
    }

    /// The expressions the host got, in order.
    static func sent(_ rig: Rig) -> [String] {
        rig.fake.requests(op: BrowserHostOp.cdp).compactMap { request in
            request.args["m"].flatMap { try? JSONDecoder().decode(JSONValue.self, from: Data($0.utf8)) }?["params"]?["expression"]?.stringValue
        }
    }

    @Test func callsOnATabQueueFIFOAndKeepTheMinimumGap() async throws {
        try await withPacedRig { rig, clock in
            _ = try await rig.service.cdp(Self.call(rig.tab, "a"))
            await clock.waitForSleepers(1)
            async let b = rig.service.cdp(Self.call(rig.tab, "b"))
            #expect(await rig.until { await rig.service.cdpWaiterCount(rig.tab) == 1 })
            async let c = rig.service.cdp(Self.call(rig.tab, "c"))
            #expect(await rig.until { await rig.service.cdpWaiterCount(rig.tab) == 2 })
            #expect(Self.sent(rig) == ["a"], "queued, not sent and not failed")
            clock.advance(by: .milliseconds(149))
            #expect(clock.sleeperCount == 1, "the gap isn't over yet")
            clock.advance(by: .milliseconds(1))
            await clock.waitForSleepers(1)
            #expect(Self.sent(rig) == ["a", "b"])
            #expect(await rig.service.cdpWaiterCount(rig.tab) == 1)
            clock.advance(by: BrowserService.defaultAgentPacing)
            await clock.waitForSleepers(1)
            #expect(Self.sent(rig) == ["a", "b", "c"])
            _ = try await (b, c)
            clock.advance(by: BrowserService.defaultAgentPacing)
            #expect(await rig.until { await rig.service.cdpLaneCount == 0 }, "an idle tab keeps no lane")
        }
    }

    @Test func anotherTabIsNotPacedBehindThisOne() async throws {
        try await withPacedRig { rig, clock in
            let other = try await rig.store.openBrowserTab(url: "https://b.test/", region: .side, in: rig.session.id,
                                                           newID: BrowserTabID(host: BrowserServiceTests.host, local: "b2"))
            _ = try await rig.service.cdp(Self.call(rig.tab, "a"))
            await clock.waitForSleepers(1)
            _ = try await rig.service.cdp(Self.call(other, "other"))
            #expect(Self.sent(rig) == ["a", "other"])
        }
    }

    @Test func aCancelledQueuedCallLeavesTheQueue() async throws {
        try await withPacedRig { rig, clock in
            _ = try await rig.service.cdp(Self.call(rig.tab, "a"))
            await clock.waitForSleepers(1)
            let queued = Task { try await rig.service.cdp(Self.call(rig.tab, "b")) }
            #expect(await rig.until { await rig.service.cdpWaiterCount(rig.tab) == 1 })
            queued.cancel()
            if case .failure(let error) = await queued.result {
                #expect(error is CancellationError, "\(error)")
            } else {
                Issue.record("a cancelled queued call answered")
            }
            #expect(await rig.service.cdpWaiterCount(rig.tab) == 0)
            clock.advance(by: BrowserService.defaultAgentPacing)
            #expect(await rig.until { await rig.service.cdpLaneCount == 0 })
            #expect(Self.sent(rig) == ["a"])
        }
    }

    /// A person takes the tab over while an agent call is in flight: that call answers, the tab stays the person's, the
    /// next call fails `browserTaken` once with nothing sent, the one after proceeds.
    @Test func aTakeoverDuringAnInFlightCallFailsTheNextCallOnceWithNothingSent() async throws {
        try await withPacedRig { rig, clock in
            _ = try await rig.service.cdp(Self.call(rig.tab, "a"))
            #expect(await rig.tabNow()?.agentActive == true)
            await clock.waitForSleepers(1)
            clock.advance(by: BrowserService.defaultAgentPacing)
            #expect(await rig.until { await rig.service.cdpLaneCount == 0 })
            rig.fake.hang(BrowserHostOp.cdp)
            async let b = rig.service.cdp(Self.call(rig.tab, "b"))
            #expect(await rig.until { Self.sent(rig) == ["a", "b"] })
            try await rig.service.control(rig.target)
            #expect(await rig.tabNow()?.agentActive == false)
            rig.fake.unhang(BrowserHostOp.cdp)
            let held = try #require(rig.fake.requests(op: BrowserHostOp.cdp).last)
            rig.fake.sendReply(BrowserHostReply(id: held.id, ok: true, result: ["m": Self.empty]))
            _ = try await b
            #expect(await rig.tabNow()?.agentActive == false, "the takeover outlives the call in flight")
            await clock.waitForSleepers(1)
            clock.advance(by: BrowserService.defaultAgentPacing)
            await expectCode(.browserTaken, containing: "tab was taken over, re-read the page") {
                _ = try await rig.service.cdp(Self.call(rig.tab, "c"))
            }
            #expect(Self.sent(rig) == ["a", "b"], "nothing reaches the host")
            await clock.waitForSleepers(1)
            clock.advance(by: BrowserService.defaultAgentPacing)
            _ = try await rig.service.cdp(Self.call(rig.tab, "d"))
            #expect(Self.sent(rig) == ["a", "b", "d"])
            #expect(await rig.tabNow()?.agentActive == true)
        }
    }

    @Test(arguments: [false, true])
    func closingOrArchivingTheTabFailsItsQueuedCallsNotFound(archive: Bool) async throws {
        try await withPacedRig { rig, _ in
            rig.fake.hang(BrowserHostOp.cdp)
            async let a = rig.service.cdp(Self.call(rig.tab, "a"))
            #expect(await rig.until { Self.sent(rig) == ["a"] })
            async let b = rig.service.cdp(Self.call(rig.tab, "b"))
            async let c = rig.service.cdp(Self.call(rig.tab, "c"))
            #expect(await rig.until { await rig.service.cdpWaiterCount(rig.tab) == 2 })
            if archive {
                try await rig.store.updateSession(rig.session.id) { $0.status = .archived }
            } else {
                try await rig.store.applyLayout(.closeTab(.browser(rig.tab)), to: rig.session.id)
            }
            do { _ = try await b; Issue.record("b answered") } catch let error as ProtocolError { #expect(error.code == .notFound) }
            do { _ = try await c; Issue.record("c answered") } catch let error as ProtocolError { #expect(error.code == .notFound) }
            let held = try #require(rig.fake.requests(op: BrowserHostOp.cdp).first)
            rig.fake.sendReply(BrowserHostReply(id: held.id, ok: true, result: ["m": Self.empty]))
            _ = try? await a
            #expect(Self.sent(rig) == ["a"], "queued calls never reach the host")
            #expect(await rig.service.cdpWaiterCount(rig.tab) == 0)
            #expect(await rig.service.cdpLaneCount == 0, "no leaked waiters or cooldowns")
        }
    }

    @Test func stoppingTheServiceFailsQueuedCallsUnavailable() async throws {
        try await withPacedRig { rig, _ in
            rig.fake.hang(BrowserHostOp.cdp)
            async let a = rig.service.cdp(Self.call(rig.tab, "a"))
            #expect(await rig.until { Self.sent(rig) == ["a"] })
            async let b = rig.service.cdp(Self.call(rig.tab, "b"))
            #expect(await rig.until { await rig.service.cdpWaiterCount(rig.tab) == 1 })
            await rig.service.stop()
            do { _ = try await b; Issue.record("b answered") } catch let error as ProtocolError { #expect(error.code == .browserUnavailable) }
            do { _ = try await a; Issue.record("a answered") } catch let error as ProtocolError { #expect(error.code == .browserUnavailable) }
            #expect(await rig.service.cdpLaneCount == 0)
        }
    }

    /// A call holds the lane of a tab whose host tab is gone (`tab.dropped`) with a waiter behind it; closing or archiving
    /// the tab fails the waiter `notFound` through the hub follow's `dropGoneCdpLanes` (no `forget(destroy:)` to do it).
    @Test(arguments: [false, true])
    func closingOrArchivingATabWithoutAHostTabFailsItsQueuedCalls(archive: Bool) async throws {
        try await withPacedRig { rig, _ in
            rig.fake.hang(BrowserHostOp.cdp)
            async let a = rig.service.cdp(Self.call(rig.tab, "a"))
            #expect(await rig.until { Self.sent(rig) == ["a"] })
            async let b = rig.service.cdp(Self.call(rig.tab, "b"))
            #expect(await rig.until { await rig.service.cdpWaiterCount(rig.tab) == 1 })
            rig.emit("tab.dropped", ["reason": "blocked", "message": "dropped"])
            #expect(await rig.until { await rig.service.hostTabCount == 0 })
            if archive {
                try await rig.store.updateSession(rig.session.id) { $0.status = .archived }
            } else {
                try await rig.store.applyLayout(.closeTab(.browser(rig.tab)), to: rig.session.id)
            }
            do { _ = try await b; Issue.record("b answered") } catch let error as ProtocolError { #expect(error.code == .notFound) }
            #expect(await rig.service.cdpWaiterCount(rig.tab) == 0)
            #expect(await rig.service.cdpLaneCount == 0)
            let held = try #require(rig.fake.requests(op: BrowserHostOp.cdp).first)
            rig.fake.sendReply(BrowserHostReply(id: held.id, ok: true, result: ["m": Self.empty]))
            _ = try? await a
            #expect(Self.sent(rig) == ["a"])
            #expect(await rig.service.cdpLaneCount == 0, "the call in flight leaves nothing behind")
        }
    }

    /// Runs `cdp` on a task that is already cancelled when the call starts.
    func cancelledCall(_ rig: Rig, _ expression: String) -> Task<BrowserCdpResult, any Error> {
        Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await rig.service.cdp(Self.call(rig.tab, expression))
        }
    }

    @Test func aCallCancelledBeforeItStartsNeitherQueuesNorTakesTheLane() async throws {
        try await withPacedRig { rig, clock in
            // Busy lane: not queued.
            _ = try await rig.service.cdp(Self.call(rig.tab, "a"))
            await clock.waitForSleepers(1)
            let queued = cancelledCall(rig, "b")
            queued.cancel()
            if case .success = await queued.result { Issue.record("a cancelled call answered") }
            #expect(await rig.service.cdpWaiterCount(rig.tab) == 0)
            clock.advance(by: BrowserService.defaultAgentPacing)
            #expect(await rig.until { await rig.service.cdpLaneCount == 0 })
            // Idle lane: not taken.
            let idle = cancelledCall(rig, "c")
            idle.cancel()
            if case .success = await idle.result { Issue.record("a cancelled call answered") }
            #expect(await rig.service.cdpLaneCount == 0, "the cancelled call holds no lane")
            _ = try await rig.service.cdp(Self.call(rig.tab, "d"))
            #expect(Self.sent(rig) == ["a", "d"])
        }
    }

    /// b is cancelled while queued behind the busy lane with c behind it: it leaves the queue (nothing sent for it), and c
    /// proceeds after the gap.
    @Test func aWaiterCancelledWhileQueuedLetsTheNextCallProceed() async throws {
        try await withPacedRig { rig, clock in
            _ = try await rig.service.cdp(Self.call(rig.tab, "a"))
            await clock.waitForSleepers(1)
            let b = Task { try await rig.service.cdp(Self.call(rig.tab, "b")) }
            #expect(await rig.until { await rig.service.cdpWaiterCount(rig.tab) == 1 })
            async let c = rig.service.cdp(Self.call(rig.tab, "c"))
            #expect(await rig.until { await rig.service.cdpWaiterCount(rig.tab) == 2 })
            b.cancel()
            if case .success = await b.result { Issue.record("a cancelled waiter answered") }
            #expect(await rig.service.cdpWaiterCount(rig.tab) == 1, "only c is left")
            clock.advance(by: BrowserService.defaultAgentPacing)
            _ = try await c
            #expect(Self.sent(rig) == ["a", "c"])
            await clock.waitForSleepers(1)
            clock.advance(by: BrowserService.defaultAgentPacing)
            #expect(await rig.until { await rig.service.cdpLaneCount == 0 })
        }
    }

    /// `stop()` lands while a call is between its tab check and its lane (#318): it must not create a lane after
    /// `failAllCdpLanes`; it fails `browserUnavailable` and a call queued behind it can't exist either.
    @Test func aStopBetweenTheTabCheckAndTheLaneCreatesNoLane() async throws {
        try await withPacedRig { rig, _ in
            let (reached, signalReached) = AsyncStream.makeStream(of: Void.self)
            let (release, releaseGate) = AsyncStream.makeStream(of: Void.self)
            await rig.service.setCdpAfterLiveTab {
                signalReached.yield()
                for await _ in release { break }
            }
            let call = Task { try await rig.service.cdp(Self.call(rig.tab, "a")) }
            for await _ in reached { break }
            await rig.service.stop()
            releaseGate.yield()
            switch await call.result {
            case .success: Issue.record("a call after stop answered")
            case .failure(let error): #expect((error as? ProtocolError)?.code == .browserUnavailable, "\(error)")
            }
            #expect(await rig.service.cdpLaneCount == 0)
            #expect(Self.sent(rig).isEmpty)
        }
    }

    /// A call whose lane was failed (archive) finishes after the tab was unarchived and a new call holds the new lane:
    /// it must not cool the new lane down (that would let a third call run beside the new call in flight).
    @Test func aCallFinishingOnAFailedLaneLeavesTheNewLaneAlone() async throws {
        try await withPacedRig { rig, clock in
            rig.fake.hang(BrowserHostOp.cdp)
            async let a = rig.service.cdp(Self.call(rig.tab, "a"))
            #expect(await rig.until { Self.sent(rig) == ["a"] })
            try await rig.store.updateSession(rig.session.id) { $0.status = .archived }
            #expect(await rig.until { await rig.service.cdpLaneCount == 0 })
            try await rig.store.updateSession(rig.session.id) { $0.status = .idle }
            async let b = rig.service.cdp(Self.call(rig.tab, "b"))
            #expect(await rig.until { Self.sent(rig) == ["a", "b"] })
            let first = try #require(rig.fake.requests(op: BrowserHostOp.cdp).first)
            rig.fake.sendReply(BrowserHostReply(id: first.id, ok: true, result: ["m": Self.empty]))
            _ = try? await a
            // Unfixed, the stale call's `leaveCdpLane` starts a cooldown on the new lane (counted synchronously) and an
            // advance hands c the lane beside b.
            #expect(await rig.service.cdpCooldownsStarted == 0, "the finished stale call started no cooldown")
            async let c = rig.service.cdp(Self.call(rig.tab, "c"))
            #expect(await rig.until { await rig.service.cdpWaiterCount(rig.tab) == 1 })
            clock.advance(by: BrowserService.defaultAgentPacing * 2)
            #expect(clock.sleeperCount == 0, "no cooldown is sleeping")
            #expect(await rig.service.cdpWaiterCount(rig.tab) == 1, "c is still queued")
            #expect(Self.sent(rig) == ["a", "b"], "c waits for b")
            let second = try #require(rig.fake.requests(op: BrowserHostOp.cdp).last)
            rig.fake.sendReply(BrowserHostReply(id: second.id, ok: true, result: ["m": Self.empty]))
            _ = try await b
            await clock.waitForSleepers(1)
            clock.advance(by: BrowserService.defaultAgentPacing)
            #expect(await rig.until { Self.sent(rig) == ["a", "b", "c"] })
            let third = try #require(rig.fake.requests(op: BrowserHostOp.cdp).last)
            rig.fake.sendReply(BrowserHostReply(id: third.id, ok: true, result: ["m": Self.empty]))
            _ = try await c
        }
    }
}
