import Foundation
import PercolatorProtocol

/// The CDP methods an agent's browser tools may call (#318): narrower than the host's audited set. Reading the page
/// (`Runtime.*`), its picture and metrics (`Page.*`), and trusted input (`Input.*`); no navigation, network, storage,
/// targets or file inputs.
enum BrowserCdpPolicy {
    static let allowedMethods: Set<String> = [
        "Runtime.evaluate", "Runtime.callFunctionOn", "Page.captureScreenshot", "Page.getLayoutMetrics",
        "Input.dispatchMouseEvent", "Input.dispatchKeyEvent", "Input.insertText",
    ]

    /// Params that choose a page's JavaScript world by id (host `IsContextParam`): refused whatever their value, since
    /// Percolator's own scripts run in another world of the page (#1707) and ids are small numbers an agent can guess.
    static let contextParams = ["contextId", "uniqueContextId", "executionContextId"]

    /// Why an agent may not make this call; nil = it may.
    static func refusal(_ call: BrowserCdpParams) -> String? {
        guard allowedMethods.contains(call.method) else { return "\(call.method) isn't allowed for browser tools" }
        guard let param = contextParams.first(where: { call.params?.objectValue?[$0] != nil }) else { return nil }
        return "\(param) isn't allowed for browser tools"
    }

    /// Only reads the page, so it runs while the person holds the tab (#1680): a script only when the tool says so, input never.
    static func reads(_ call: BrowserCdpParams) -> Bool {
        call.method.hasPrefix("Page.") || (call.method.hasPrefix("Runtime.") && call.reads == true)
    }
}

extension BrowserCdpParams {
    /// The host's `cdp` argument `m`: `{"method"[,"params"]}`, sorted keys, slashes unescaped.
    func hostMessage() throws -> String {
        var call: [String: JSONValue] = ["method": .string(method)]
        if let params { call["params"] = params }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(JSONValue.object(call)), as: UTF8.self)
    }
}

extension BrowserCdpResult {
    /// The host's `result.m`: `{"result":<raw>}` (a missing raw result is `{}`) or `{"error":<raw>}`. Missing or not JSON
    /// → `internalError`.
    init(hostAnswer raw: String?) throws {
        guard let raw, let json = try? JSONDecoder().decode(JSONValue.self, from: Data(raw.utf8)), json.objectValue != nil else {
            throw ProtocolError(code: .internalError, message: "The browser sent no CDP answer")
        }
        if let error = json["error"] {
            self.init(error: BrowserCdpError(code: error["code"]?.intValue, message: error["message"]?.stringValue ?? "CDP error"))
        } else {
            self.init(result: json["result"] ?? .object([:]))
        }
    }
}

/// One tab's CDP lane (#318): present while a call holds it or its cooldown runs; `waiters` in arrival order.
struct BrowserCdpLane {
    /// Identifies this lane instance: a call leaves only the lane it entered (a failed lane may be recreated meanwhile).
    let id: Int
    var waiters: [(id: Int, continuation: CheckedContinuation<Int, any Error>)] = []
    /// The pacing gap after the last call (its token and task); nil while a call holds the lane.
    var cooldown: (token: Int, task: Task<Void, Never>)?
}

extension BrowserService {
    /// An agent's CDP call (#318, `browser.cdp`; `RequestHandler` lets only a tool scope on its own session's tab through).
    /// Checked before anything: params (`validationProblem`), `BrowserCdpPolicy.refusal` (`invalidRequest` naming the method or param), the tab.
    /// Then it waits its turn on the tab's FIFO lane (`agentPacing` after the previous call ended; a closed or archived tab
    /// fails the queue `notFound`, `stop` `browserUnavailable`), and at its turn runs as every agent op (`perform`:
    /// takeover -> `browserTaken` once with nothing sent, lazy agent-origin host tab). The host's answer (result or CDP
    /// error) is the answer.
    func cdp(_ params: BrowserCdpParams, agent: AgentID? = nil) async throws -> BrowserCdpResult {
        if let problem = params.validationProblem() { throw ProtocolError(code: .invalidRequest, message: problem) }
        if let refusal = BrowserCdpPolicy.refusal(params) { throw ProtocolError(code: .invalidRequest, message: refusal) }
        guard !stopped, client != nil else { throw Self.unavailable }
        _ = try await liveTab(params.tabID)
        await cdpAfterLiveTab?()
        let args = ["m": try params.hostMessage()]
        let lane = try await enterCdpLane(params.tabID)
        let request = BrowserHostRequest(op: BrowserHostOp.cdp, tab: params.tabID.local, args: args)
        let reads = BrowserCdpPolicy.reads(params)
        do {
            let reply = try await perform(
                params.tabID, origin: .agent, agent: agent, reads: reads, awaitsLoad: true, pointer: reads ? nil : params.pointer
            ) { client, _ in try await client.send(request) }
            let waited = waitedForCursor.remove(params.tabID) != nil
            leaveCdpLane(params.tabID, lane: lane)
            var answer = try BrowserCdpResult(hostAnswer: reply?.result?["m"])
            if waited { answer.waited = true }
            return answer
        } catch {
            waitedForCursor.remove(params.tabID)
            leaveCdpLane(params.tabID, lane: lane)
            throw error
        }
    }

    func setCdpAfterLiveTab(_ hook: (@Sendable () async -> Void)?) { cdpAfterLiveTab = hook }
    /// Test seam: cooldowns started so far (a call leaving its lane starts one).
    var cdpCooldownsStarted: Int { nextCdpCooldown }
    /// Test seam: calls waiting on the tab's lane.
    func cdpWaiterCount(_ id: BrowserTabID) -> Int { cdpLanes[id]?.waiters.count ?? 0 }
    /// Test seam: tabs with a lane (busy or cooling down).
    var cdpLaneCount: Int { cdpLanes.count }

    static func noSuchTab(_ id: BrowserTabID) -> ProtocolError {
        ProtocolError(code: .notFound, message: "No such browser tab \(id)")
    }

    private func newCdpLane() -> BrowserCdpLane {
        nextCdpLane += 1
        return BrowserCdpLane(id: nextCdpLane)
    }

    /// Takes the tab's lane, or waits in its FIFO; a cancelled waiter leaves the queue (`CancellationError`). Returns the
    /// lane's id for `leaveCdpLane`. Everything up to the waiter's registration runs without suspending, so: a task
    /// cancelled before it never queues (`checkCancellation`), and one cancelled while registering has its `onCancel`
    /// hop (an actor job) run only after the waiter is in the queue and finds it. A `stop()` that landed during the
    /// caller's earlier awaits (`liveTab`) already failed every lane: no lane is created after it.
    private func enterCdpLane(_ id: BrowserTabID) async throws -> Int {
        try Task.checkCancellation()
        guard !stopped else { throw Self.unavailable }
        guard cdpLanes[id] != nil else {
            let lane = newCdpLane()
            cdpLanes[id] = lane
            return lane.id
        }
        nextCdpWaiter += 1
        let waiter = nextCdpWaiter
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Int, any Error>) in
                if cdpLanes[id] == nil {
                    let lane = newCdpLane()
                    cdpLanes[id] = lane
                    continuation.resume(returning: lane.id)
                } else {
                    cdpLanes[id]?.waiters.append((waiter, continuation))
                }
            }
        } onCancel: {
            Task { await self.cancelCdpWaiter(id, waiter) }
        }
    }

    private func cancelCdpWaiter(_ id: BrowserTabID, _ waiter: Int) {
        guard var lane = cdpLanes[id], let index = lane.waiters.firstIndex(where: { $0.id == waiter }) else { return }
        let entry = lane.waiters.remove(at: index)
        cdpLanes[id] = lane
        entry.continuation.resume(throwing: CancellationError())
    }

    /// The call is done: the lane cools down for `agentPacing`, then goes to the next waiter (or away).
    /// A lane failed and recreated since the call entered (`lane` differs) is not this call's to cool down.
    private func leaveCdpLane(_ id: BrowserTabID, lane laneID: Int, cooldown: Bool = true) {
        guard cdpLanes[id]?.id == laneID, !stopped else { return }
        guard cooldown else {
            handOffCdpLane(id)
            return
        }
        nextCdpCooldown += 1
        let token = nextCdpCooldown
        let clock = self.clock
        let pacing = agentPacing
        let task = Task {
            try? await clock.sleep(for: pacing)
            guard !Task.isCancelled else { return }
            self.cooledDown(id, token: token)
        }
        cdpLanes[id]?.cooldown = (token, task)
    }

    private func cooledDown(_ id: BrowserTabID, token: Int) {
        guard cdpLanes[id]?.cooldown?.token == token else { return }
        handOffCdpLane(id)
    }

    /// The lane goes to the next waiter (or away).
    private func handOffCdpLane(_ id: BrowserTabID) {
        guard var lane = cdpLanes[id] else { return }
        lane.cooldown?.task.cancel()
        lane.cooldown = nil
        guard !lane.waiters.isEmpty else {
            cdpLanes[id] = nil
            return
        }
        let next = lane.waiters.removeFirst()
        cdpLanes[id] = lane
        next.continuation.resume(returning: lane.id)
    }

    /// Fails every call queued on the tab with `error` and drops its lane (a call in flight finishes on its own).
    func failCdpLane(_ id: BrowserTabID, with error: ProtocolError) {
        guard let lane = cdpLanes.removeValue(forKey: id) else { return }
        lane.cooldown?.task.cancel()
        for waiter in lane.waiters { waiter.continuation.resume(throwing: error) }
    }

    func failAllCdpLanes() {
        for id in Array(cdpLanes.keys) { failCdpLane(id, with: Self.unavailable) }
    }
}
