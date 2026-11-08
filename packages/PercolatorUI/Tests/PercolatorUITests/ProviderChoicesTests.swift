import PercolatorProtocol
import Testing

@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct ProviderChoicesTests {
    static let realClaude = ProviderInfo(
        id: .claude, displayName: "Claude", available: true,
        permissionModes: AgentSettings.permissionModes.map { ModeInfo(value: $0, label: $0.uppercased()) },
        effortLevels: AgentSettings.effortLevels, usageWindows: true)
    static let other = ProviderInfo(
        id: "codex", displayName: "Codex", available: true,
        permissionModes: [ModeInfo(value: "default", label: "Ask me"), ModeInfo(value: "yolo", label: "Full access")],
        effortLevels: ["fast"], usageWindows: false)

    @Test func claudeWithoutAProviderUsesTheBuiltInLists() {
        let c = ProviderChoices(provider: nil)
        #expect(c.modes == StatusBarModel.claudeModes)
        #expect(c.defaultModes == AgentSettings.permissionModes)
        #expect(c.efforts == AgentSettings.effortLevels)
        #expect(c.usageWindows && c.isClaude)
        #expect(c.models(catalog: []) == StatusBarModel.builtInModels)
        #expect(c.label(forMode: "default") == "Manual")
    }

    @Test func claudeNotYetReportedEqualsNil() {
        #expect(ProviderChoices(provider: .unknown(.claude)) == ProviderChoices(provider: nil))
    }

    @Test func availableClaudeKeepsItsMenuModesWithoutDontAsk() {
        let c = ProviderChoices(provider: Self.realClaude)
        #expect(c.modes == ["manual", "acceptEdits", "plan", "auto", "bypassPermissions"])
        #expect(c.defaultModes == AgentSettings.permissionModes)
        #expect(c.label(forMode: "plan") == "Plan")
        #expect(c.normalized(mode: "default") == "manual")
        #expect(c.efforts == AgentSettings.effortLevels)
    }

    @Test func anotherProviderUsesItsOwnLists() {
        let c = ProviderChoices(provider: Self.other)
        #expect(c.modes == ["default", "yolo"] && c.defaultModes == c.modes)
        #expect(c.label(forMode: "default") == "Ask me")
        #expect(c.label(forMode: "other") == "other")
        #expect(c.normalized(mode: "default") == "default")
        #expect(c.efforts == ["fast"] && !c.usageWindows)
        #expect(c.models(catalog: []).isEmpty)
    }

    @Test func anUnknownProviderOffersNothing() {
        let c = ProviderChoices(provider: .unknown("mystery"))
        #expect(c.modes.isEmpty && c.defaultModes.isEmpty && c.efforts.isEmpty && !c.usageWindows)
        #expect(c.label(forMode: "x") == "x")
    }
}
