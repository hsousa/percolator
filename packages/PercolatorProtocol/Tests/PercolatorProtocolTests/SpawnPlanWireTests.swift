import Foundation
import Testing
@testable import PercolatorProtocol

/// #1069 (ADR 0032): spawn consent is a declared plan, stored on `Session.plan`, answered asynchronously.
@Suite(.timeLimit(.minutes(1))) struct SpawnPlanWireTests {
    static let session = SessionID(host: HostID(rawValue: "h"), local: "s")
    static let child = SessionID(host: HostID(rawValue: "h"), local: "c")

    /// Every field set (also the message field pin sample).
    static let plan = SpawnPlan(
        id: "p", summary: "Work the epic", mode: .parallel,
        items: [SpawnPlanItem(
            id: "i", title: "Wire", purpose: "add the plan", provider: .codex, model: "m", workspace: .root, childID: child,
            request: SessionSpawnParams(sessionID: session, prompt: "full prompt"), promptExcerpt: "full prompt"
        )],
        state: .approved, approvedBy: .person, requestedAt: Date(timeIntervalSince1970: 0),
        agentID: AgentID(host: HostID(rawValue: "h"), local: "a")
    )

    private func json(_ value: some Encodable, persisting: Bool = false) throws -> String {
        let encoder = PercolatorJSON.encoder()
        if persisting { encoder.userInfo[.persistsSpawnRequests] = true }
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try PercolatorJSON.decoder().decode(type, from: Data(json.utf8))
    }

    private func makeSession() -> Session {
        Session(
            id: Self.session, projectID: ProjectID(host: HostID(rawValue: "h"), local: "p"), name: "n", workspace: .root, status: .idle,
            agents: [], createdAt: Date(timeIntervalSince1970: 0), lastActivityAt: Date(timeIntervalSince1970: 0)
        )
    }

    @Test func aPendingPlanIsPinnedByGoldenJSON() throws {
        let plan = SpawnPlan(
            id: "p", summary: "s", items: [SpawnPlanItem(id: "i", title: "t", purpose: "u")], requestedAt: Date(timeIntervalSince1970: 0)
        )
        let text = try json(plan)
        #expect(text == #"{"id":"p","items":[{"id":"i","purpose":"u","title":"t","workspace":"worktree"}],"mode":"sequential","requestedAt":"1970-01-01T00:00:00.000Z","state":"pending","summary":"s"}"#)
        #expect(try decode(SpawnPlan.self, text) == plan)
        #expect(plan.isPending && !plan.isSpent && plan.unspentItems.count == 1)
    }

    @Test func anImplicitRequestRidesOnlyThePersistedFile() throws {
        let wire = try json(Self.plan)
        #expect(!wire.contains("full prompt\"}") && !wire.contains(#""request""#))
        #expect(try decode(SpawnPlan.self, wire).items[0].request == nil)
        let stored = try json(Self.plan, persisting: true)
        #expect(stored.contains(#""request":{"prompt":"full prompt","sessionID":"h:s"}"#))
        #expect(try decode(SpawnPlan.self, stored) == Self.plan)
        #expect(try decode(SpawnPlan.self, stored).items[0].isImplicit)
    }

    @Test func aSpentItemCarriesItsChild() {
        #expect(Self.plan.items[0].isSpent && Self.plan.isSpent && Self.plan.unspentItems.isEmpty)
    }

    @Test func aPlanDropsBadItemsAloneAndCutsPastTheMaximum() throws {
        var items = (0..<(SpawnPlan.maxItems + 3)).map { #"{"id":"i\#($0)","title":"t"}"# }
        items.insert(#"{"title":"no id"}"#, at: 1)
        let text = #"{"id":"p","items":[\#(items.joined(separator: ","))],"state":"approved","requestedAt":"1970-01-01T00:00:00Z","mode":"later","approvedBy":7}"#
        let plan = try decode(SpawnPlan.self, text)
        #expect(plan.items.count == SpawnPlan.maxItems && plan.items[1].id == "i1")
        #expect(plan.mode == .sequential && plan.approvedBy == nil && plan.summary == "")
        #expect(plan.items[0].purpose == "" && plan.items[0].workspace == .worktree)
    }

    @Test func aMalformedItemFieldReadsItsDefault() throws {
        let item = try decode(SpawnPlanItem.self, #"{"id":"i","title":"t","provider":7,"model":[1],"workspace":"cloud","childID":4}"#)
        #expect(item.provider == nil && item.model == nil && item.workspace == .worktree && item.childID == nil)
    }

    @Test(arguments: [#"{"id":"p","items":[],"requestedAt":"1970-01-01T00:00:00Z"}"#, #"{"id":"p","items":[],"state":"done","requestedAt":"1970-01-01T00:00:00Z"}"#])
    func aPlanWithoutAKnownStateIsDroppedBySession(planJSON: String) throws {
        let text = try json(makeSession()).replacingOccurrences(of: #""id":"h:s""#, with: #""id":"h:s","plan":\#(planJSON)"#)
        let session = try decode(Session.self, text)
        #expect(session.plan == nil)
    }

    @Test func aSessionRoundTripsItsPlanAndGrant() throws {
        var session = makeSession()
        session.plan = Self.plan
        session.spawnGrant = .allow
        let text = try json(session, persisting: true)
        let decoded = try decode(Session.self, text)
        #expect(decoded.plan == Self.plan && decoded.spawnGrant == .allow)
        #expect(!(try json(makeSession())).contains("plan"))
    }

    @Test func aStoredSpawnBudgetDecodesAndIsIgnored() throws {
        let text = try json(makeSession()).replacingOccurrences(of: #""id":"h:s""#, with: #""id":"h:s","spawnBudget":{"max":5,"spent":2,"maxConcurrent":2}"#)
        let session = try decode(Session.self, text)
        #expect(session.plan == nil)
        #expect(!(try json(session)).contains("spawnBudget"))
    }

    @Test func anUnknownGrantReadsNil() throws {
        let text = try json(makeSession()).replacingOccurrences(of: #""id":"h:s""#, with: #""id":"h:s","spawnGrant":"always""#)
        #expect(try decode(Session.self, text).spawnGrant == nil)
    }

    @Test func thePlanRequestIsPinnedByGoldenJSONAndStrict() throws {
        let params = SessionPlanParams(
            sessionID: Self.session, summary: "s", mode: .parallel,
            items: [SpawnPlanDraftItem(title: "t", purpose: "p", projectRoot: true)]
        )
        let envelope = Envelope.request(id: 1, .sessionPlan(params))
        let text = try json(envelope)
        #expect(text == #"{"id":1,"method":"session.plan","params":{"items":[{"projectRoot":true,"purpose":"p","title":"t"}],"mode":"parallel","sessionID":"h:s","summary":"s"},"type":"req"}"#)
        #expect(try decode(Envelope.self, text) == envelope)
        #expect(throws: DecodingError.self) { try decode(SessionPlanParams.self, #"{"sessionID":"h:s","summary":"s","mode":"later","items":[]}"#) }
        #expect(throws: DecodingError.self) { try decode(SessionPlanParams.self, #"{"sessionID":"h:s","summary":"s","mode":"parallel","items":[{"purpose":"p"}]}"#) }
    }

    @Test func theAnswerAndRevokeRequestsArePinnedByGoldenJSON() throws {
        let answer = Envelope.request(id: 2, .sessionPlanAnswer(SpawnPlanAnswerParams(sessionID: Self.session, planID: "p", answer: .allow)))
        #expect(try json(answer) == #"{"id":2,"method":"session.plan.answer","params":{"answer":"allow","planID":"p","sessionID":"h:s"},"type":"req"}"#)
        #expect(try decode(Envelope.self, try json(answer)) == answer)
        #expect(throws: DecodingError.self) { try decode(SpawnPlanAnswerParams.self, #"{"sessionID":"h:s","planID":"p","answer":"always"}"#) }
        let revoke = Envelope.request(id: 3, .sessionRevokePlan(SessionTarget(sessionID: Self.session)))
        #expect(try json(revoke) == #"{"id":3,"method":"session.revokePlan","params":{"sessionID":"h:s"},"type":"req"}"#)
        #expect(try decode(Envelope.self, try json(revoke)) == revoke)
    }

    @Test func theProjectOverrideRequestIsPinnedAndTheFieldTolerant() throws {
        let project = ProjectID(host: HostID(rawValue: "h"), local: "p")
        let set = Envelope.request(id: 4, .projectSetPlanApproval(ProjectPlanApprovalParams(projectID: project, value: .allow)))
        #expect(try json(set) == #"{"id":4,"method":"project.setPlanApproval","params":{"projectID":"h:p","value":"allow"},"type":"req"}"#)
        #expect(try decode(Envelope.self, try json(set)) == set)
        let clear = try decode(ProjectPlanApprovalParams.self, #"{"projectID":"h:p"}"#)
        #expect(clear.value == nil)
        #expect(throws: DecodingError.self) { try decode(ProjectPlanApprovalParams.self, #"{"projectID":"h:p","value":"sometimes"}"#) }
        var model = Project(id: project, name: "p", path: "/p", isGitRepository: true)
        model.planApproval = .ask
        let text = try json(model)
        #expect(text.contains(#""planApproval":"ask""#))
        #expect(try decode(Project.self, text).planApproval == .ask)
        #expect(try decode(Project.self, text.replacingOccurrences(of: #""ask""#, with: #""never""#)).planApproval == nil)
    }

    @Test func theAnswersArePinnedByGoldenJSON() throws {
        let pending = Envelope.response(id: 5, .spawnPending(SpawnPending(planID: "p", itemID: "i")))
        #expect(try json(pending) == #"{"id":5,"ok":true,"result":{"kind":"spawnPending","value":{"itemID":"i","planID":"p"}},"type":"res"}"#)
        #expect(try decode(Envelope.self, try json(pending)) == pending)
        let plan = Envelope.response(id: 6, .spawnPlan(Self.plan))
        #expect(try decode(Envelope.self, try json(plan)) == .response(id: 6, .spawnPlan({
            var wire = Self.plan
            wire.items[0].request = nil
            return wire
        }())))
    }

    @Test func theHostSettingsCarryThePolicyAndCapTolerantly() throws {
        let settings = HostSettings(autoName: .init(enabled: true, model: []), xcslotShims: true, planApproval: .allow, maxLiveChildren: 4)
        let text = try json(settings)
        #expect(text.contains(#""planApproval":"allow""#) && text.contains(#""maxLiveChildren":4"#))
        let decoded = try decode(HostSettings.self, text)
        #expect(decoded.planApproval == .allow && decoded.maxLiveChildren == 4)
        let bad = text.replacingOccurrences(of: #""allow""#, with: #""x""#).replacingOccurrences(of: #""maxLiveChildren":4"#, with: #""maxLiveChildren":"x""#)
        #expect(try decode(HostSettings.self, bad).planApproval == nil && decode(HostSettings.self, bad).maxLiveChildren == nil)
        #expect(HostSettingKey.planApproval == "sessions.planApproval" && HostSettingKey.maxLiveChildren == "sessions.maxLiveChildren")
    }

    @Test func theLiveChildrenCapClamps() {
        #expect(LiveChildrenCap.defaultValue == 8)
        #expect(LiveChildrenCap.clamped(0) == 1 && LiveChildrenCap.clamped(99) == SpawnPlan.maxItems && LiveChildrenCap.clamped(5) == 5)
    }
}
