import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// #1069 (ADR 0032): the card a pending spawn plan raises: what the agent says it will start, then Allow N / Deny.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct SpawnApprovalModelTests {
    static let session = SessionID(host: HostID(rawValue: "h"), local: "s")

    static func pending(items count: Int = 2, summary: String = "work the epic", mode: SpawnPlanMode = .parallel) -> PendingSpawnPlan {
        var items = (0..<count).map { SpawnPlanItem(id: "i\($0)", title: "#\($0)", purpose: "part \($0)") }
        if count > 1 {
            items[1].provider = .codex
            items[1].model = "m"
            items[1].workspace = .root
        }
        return PendingSpawnPlan(
            sessionID: session, sessionName: "epic",
            plan: SpawnPlan(id: "p", summary: summary, mode: mode, items: items, requestedAt: Date(timeIntervalSince1970: 0))
        )
    }

    private final class Sent: @unchecked Sendable {
        var answers: [SpawnApprovalAnswer] = []
        var plans: [String] = []
        var failure: (any Error)?
    }

    private func model(_ pending: PendingSpawnPlan = Self.pending(), host: String? = nil, sent: Sent = Sent()) -> SpawnApprovalModel {
        let model = SpawnApprovalModel(pending: pending, hostName: host) { plan, answer in
            sent.answers.append(answer)
            sent.plans.append(plan.id)
            if let failure = sent.failure { throw failure }
        }
        model.arm()
        return model
    }

    @Test func eachButtonSendsItsAnswerForThePlan() async {
        let sent = Sent()
        let model = model(sent: sent)
        await model.answer(.allow)
        await model.answer(.deny)
        #expect(sent.answers == [.allow, .deny] && sent.plans == ["p", "p"])
    }

    @Test func nothingIsSentBeforeTheCardIsArmed() async {
        let sent = Sent()
        let model = SpawnApprovalModel(pending: Self.pending(), hostName: nil) { _, answer in sent.answers.append(answer) }
        #expect(!model.canAct)
        await model.answer(.allow)
        #expect(sent.answers.isEmpty)
        model.arm()
        #expect(model.canAct)
    }

    @Test func theTextCountsTheSessionsAndMarksTheSummaryAsTheAgents() {
        let model = model()
        #expect(model.title == "Start 2 sessions?" && model.allowTitle == "Allow 2")
        #expect(model.summaryLine == "As described by the agent: work the epic")
        #expect(model.modeLine == "In parallel")
        #expect(model.askerLine == "“epic” asks")
        #expect(self.model(host: "Studio").askerLine == "“epic” on Studio asks")
        let one = self.model(Self.pending(items: 1, summary: ""))
        #expect(one.title == "Start a session?" && one.allowTitle == "Allow" && one.summaryLine == nil && one.modeLine == nil)
        #expect(self.model(Self.pending(mode: .sequential)).modeLine == "One at a time")
    }

    @Test func itemsShowTheirNonDefaultChoicesAndAnImplicitOnesPrompt() {
        var pending = Self.pending()
        pending.plan.items.append(SpawnPlanItem(id: "x", title: "fix it", purpose: "", promptExcerpt: "fix the flaky test"))
        let items = model(pending).items
        #expect(items[0].detail == nil && items[0].text == "part 0" && !items[0].isPrompt)
        #expect(items[1].detail == "project root · codex · m")
        #expect(items[2].text == "fix the flaky test" && items[2].isPrompt)
    }

    /// #1132 (ADR 0034): an item outside the asking session's project names it first; an unknown one still says so.
    @Test func aCrossProjectItemNamesItsProject() {
        let relay = ProjectID(host: Self.session.host, local: "r")
        var pending = Self.pending()
        pending.plan.items[0].projectID = relay
        pending.plan.items[1].projectID = ProjectID(host: Self.session.host, local: "gone")
        pending.projectNames = [relay: "push relay"]
        let items = model(pending).items
        #expect(items[0].detail == "in push relay")
        #expect(items[1].detail == "in another project · project root · codex · m")
    }

    /// #1454: agents in the asking session itself, alone or beside sessions; what they share is said.
    @Test func agentsAreNamedAsSuch() {
        var pending = Self.pending()
        #expect(model(pending).eyebrow == "New sessions · from “epic”" && !model(pending).footnote.contains("checkout"))
        pending.plan.items[0].workspace = .session
        let mixed = model(pending)
        #expect(mixed.title == "Start 2 sessions and agents?" && mixed.eyebrow == "New sessions and agents · from “epic”")
        #expect(mixed.items[0].detail == "agent in this session" && mixed.items[1].detail == "project root · codex · m")
        #expect(mixed.footnote.contains("Agents work in this session's checkout") && mixed.footnote.contains("exactly these 2"))
        pending.plan.items[1].workspace = .session
        let agents = model(pending)
        #expect(agents.title == "Add 2 agents?" && agents.eyebrow == "New agents · from “epic”" && agents.footnote.contains("these 2 agents"))
        #expect(agents.items[1].detail == "agent in this session · codex · m")
        pending.plan.items.removeLast()
        #expect(model(pending).title == "Add an agent?" && model(pending).footnote.contains("adds this agent only"))
    }

    @Test func aLongPlanCollapsesAfterFiveUntilExpanded() {
        let model = model(Self.pending(items: 8))
        #expect(model.visibleItems.count == SpawnApprovalModel.collapsedItems && model.hiddenCount == 3)
        model.isExpanded = true
        #expect(model.visibleItems.count == 8 && model.hiddenCount == 0)
        #expect(self.model(Self.pending(items: 5)).hiddenCount == 0)
    }

    @Test func notFoundNeedsNothing() async {
        let sent = Sent()
        sent.failure = ProtocolError(code: .notFound, message: "gone")
        let model = model(sent: sent)
        await model.answer(.allow)
        #expect(!model.answerFailed && !model.notThePerson && !model.isWorking)
    }

    @Test func aRefusalAsNotThePersonStopsAnswering() async {
        let sent = Sent()
        sent.failure = ProtocolError(code: .personRequired, message: "no")
        let model = model(sent: sent)
        await model.answer(.allow)
        #expect(model.notThePerson && !model.canAct)
    }

    @Test func anyOtherFailureShowsOneLineAndAllowsARetry() async {
        let sent = Sent()
        sent.failure = ProtocolError(code: .internalError, message: "boom")
        let model = model(sent: sent)
        await model.answer(.allow)
        #expect(model.answerFailed && model.canAct)
        sent.failure = nil
        await model.answer(.allow)
        #expect(!model.answerFailed)
    }
}
