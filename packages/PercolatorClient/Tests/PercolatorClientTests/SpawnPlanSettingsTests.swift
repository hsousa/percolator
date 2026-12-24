import PercolatorProtocol
import Testing
@testable import PercolatorClient

/// #1069 (ADR 0032): the host's plan approval and live-children rows, a project's override picker.
@Suite(.timeLimit(.minutes(1))) struct SpawnPlanSettingsTests {
    private func host(approval: PlanApproval? = nil, cap: Int? = nil) -> HostSettings {
        HostSettings(autoName: .init(enabled: true, model: []), xcslotShims: true, planApproval: approval, maxLiveChildren: cap)
    }

    @Test func approvalDefaultsToAskAndWritesOnlyAChange() {
        #expect(PlanApprovalSetting(host: nil).value == .ask)
        #expect(PlanApprovalSetting(host: host()).value == .ask)
        let allow = PlanApprovalSetting(host: host(approval: .allow))
        #expect(allow.value == .allow && allow.write(.allow) == nil && allow.write(.ask) == .ask)
    }

    @Test func theCapShowsTheBuiltInEightOrThePublishedValueClamped() {
        #expect(LiveChildrenSetting(host: nil).cap == 8)
        #expect(LiveChildrenSetting(host: host(cap: 3)).cap == 3)
        #expect(LiveChildrenSetting(host: host(cap: 0)).cap == 1)
        #expect(LiveChildrenSetting(host: host(cap: 500)).cap == SpawnPlan.maxItems)
    }

    @Test func aCapWriteIsClampedAndSkippedWhenNothingChanges() {
        let setting = LiveChildrenSetting(host: host(cap: 8))
        #expect(setting.write(8) == nil && setting.write(6) == 6 && setting.write(0) == 1 && setting.write(999) == SpawnPlan.maxItems)
    }

    @Test func theProjectChoiceMapsToItsOverride() {
        #expect(ProjectPlanApprovalChoice(nil) == .host && ProjectPlanApprovalChoice(.ask) == .ask && ProjectPlanApprovalChoice(.allow) == .allow)
        #expect(ProjectPlanApprovalChoice.allCases.map(\.override) == [nil, .ask, .allow])
    }

    @Test func thePlanMenuLabelCountsWhatIsLeftOrSaysItWaits() {
        let child = SessionID(host: HostID(rawValue: "h"), local: "c")
        let items = [SpawnPlanItem(id: "a", title: "a", purpose: "", childID: child), SpawnPlanItem(id: "b", title: "b", purpose: ""), SpawnPlanItem(id: "c", title: "c", purpose: "")]
        let approved = SpawnPlan(id: "p", summary: "", items: items, state: .approved, requestedAt: .distantPast)
        #expect(approved.menuLabel == "Plan: 2 of 3 sessions left")
        var pending = approved
        pending.state = .pending
        #expect(pending.menuLabel == "Plan waiting for you (3 sessions)")
        pending.items[0].workspace = .session
        #expect(pending.contents == .mixed && pending.menuLabel == "Plan waiting for you (3 sessions and agents)")
        pending.items = [pending.items[0]]
        #expect(pending.contents == .agents && pending.menuLabel == "Plan waiting for you (1 agent)")
        pending.state = .approved
        #expect(pending.menuLabel == "Plan: 0 of 1 agent left")
    }
}
