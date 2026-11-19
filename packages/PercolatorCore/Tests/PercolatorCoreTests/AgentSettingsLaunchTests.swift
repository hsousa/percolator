import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// Launch flags from the resolved settings: the agent's pick over the layered config, per field (#139, #248).
@Suite(.timeLimit(.minutes(1))) struct AgentSettingsLaunchTests {
    static let id = "00000000-0000-4000-8000-000000000001"

    func config(_ json: String) throws -> ResolvedConfig {
        ResolvedConfig(try JSONDecoder().decode(PercolatorConfig.self, from: Data(json.utf8)))
    }

    func arguments(_ config: ResolvedConfig, _ settings: AgentSettings?) -> [String] {
        ClaudeLaunch.configuration(
            binary: URL(fileURLWithPath: "/bin/claude"), conversationID: Self.id, resume: false, config: config, settings: settings,
            projectPath: "/code/app", workspace: URL(fileURLWithPath: "/code/app"), baseEnvironment: [:]
        ).arguments
    }

    @Test func noSettingsKeepsTodaysArguments() throws {
        let config = try config(#"{"agent": {"model": "opus", "permissionMode": "acceptEdits", "appendSystemPrompt": "be brief"}}"#)
        let today = ClaudeLaunch.baseArguments + [
            "--session-id", Self.id, "--model=opus", "--permission-mode", "acceptEdits", "--append-system-prompt", "be brief",
        ]
        #expect(arguments(config, nil) == today)
        #expect(arguments(config, AgentSettings.resolved(agent: nil, config: config, provider: nil)) == today)
        let empty = try self.config("{}")
        #expect(arguments(empty, AgentSettings.resolved(agent: AgentSettings(), config: empty, provider: nil))
            == ClaudeLaunch.baseArguments + ["--session-id", Self.id])
    }

    @Test func resolutionIsAgentThenConfigPerField() throws {
        let config = try config(#"{"agent": {"model": "haiku", "permissionMode": "plan"}}"#)
        #expect(AgentSettings.resolved(agent: nil, config: config, provider: nil) == AgentSettings(model: "haiku", permissionMode: "plan"))
        let agent = AgentSettings(model: "opus", effort: "high")
        #expect(AgentSettings.resolved(agent: agent, config: config, provider: nil)
            == AgentSettings(model: "opus", effort: "high", permissionMode: "plan"))
        #expect(AgentSettings.resolved(agent: AgentSettings(permissionMode: "auto"), config: try self.config("{}"), provider: nil)
            == AgentSettings(permissionMode: "auto"))
    }

    /// A config value the agent's provider doesn't accept is dropped per field (the CLI default instead of a failed
    /// launch); the valid fields still apply (#248).
    @Test func configFieldsTheProviderRefusesAreDropped() throws {
        let codex = ProviderInfo(
            id: .codex, displayName: "Codex", available: true, permissionModes: CodexProvider.modes, effortLevels: CodexProvider.efforts)
        let claudeOnly = try config(#"{"agent": {"model": "gpt", "effort": "high", "permissionMode": "plan"}}"#)
        #expect(AgentSettings.resolved(agent: nil, config: claudeOnly, provider: codex) == AgentSettings(model: "gpt", effort: "high"))
        let codexOnly = try config(#"{"agent": {"effort": "ultra", "permissionMode": "full-access"}}"#)
        #expect(AgentSettings.resolved(agent: nil, config: codexOnly, provider: nil) == AgentSettings())
        #expect(AgentSettings.resolved(agent: nil, config: codexOnly, provider: codex) == AgentSettings(effort: "ultra", permissionMode: "full-access"))
        #expect(AgentSettings.resolved(agent: AgentSettings(effort: "low"), config: codexOnly, provider: nil) == AgentSettings(effort: "low"))
    }

    static let codex = ProviderInfo(
        id: .codex, displayName: "Codex", available: true, permissionModes: CodexProvider.modes, effortLevels: CodexProvider.efforts)

    /// Rank (#668): agent pick > layered `agent.*` (project, legacy global) > the agent's provider's host default > CLI default.
    @Test func hostProviderDefaultsRankBelowAgentAndLayeredConfig() throws {
        let hostOnly = try config(#"{"claude": {"model": "opus", "effort": "high", "permissionMode": "plan"}}"#)
        #expect(AgentSettings.resolved(agent: nil, config: hostOnly, provider: nil) == AgentSettings(model: "opus", effort: "high", permissionMode: "plan"))
        let layered = try config(#"{"agent": {"model": "haiku"}, "claude": {"model": "opus", "effort": "high"}}"#)
        #expect(AgentSettings.resolved(agent: nil, config: layered, provider: nil) == AgentSettings(model: "haiku", effort: "high"))
        #expect(AgentSettings.resolved(agent: AgentSettings(effort: "low"), config: layered, provider: nil)
            == AgentSettings(model: "haiku", effort: "low"))
        // The launch passes the host default as a flag.
        #expect(Array(arguments(hostOnly, nil).suffix(5)) == ["--model=opus", "--effort", "high", "--permission-mode", "plan"])
    }

    /// Each provider's default applies to its own agents only: a Claude default never reaches a Codex agent (#668).
    @Test func hostDefaultsArePerProvider() throws {
        let both = try config(#"{"claude": {"model": "opus", "effort": "high"}, "codex": {"model": "gpt-5", "effort": "ultra", "permissionMode": "read-only"}}"#)
        #expect(AgentSettings.resolved(agent: nil, config: both, provider: Self.codex)
            == AgentSettings(model: "gpt-5", effort: "ultra", permissionMode: "read-only"))
        #expect(AgentSettings.resolved(agent: nil, config: both, provider: nil) == AgentSettings(model: "opus", effort: "high"))
        let claudeOnly = try config(#"{"claude": {"model": "opus"}}"#)
        #expect(AgentSettings.resolved(agent: nil, config: claudeOnly, provider: Self.codex) == AgentSettings())
    }

    /// A hand-edited host default the provider refuses, or one that would run unattended, is dropped alone (#668).
    @Test func invalidOrDangerousHostDefaultsAreDropped() throws {
        let hostile = try config(#"{"claude": {"model": "opus\u0007", "effort": "ultra", "permissionMode": "bypassPermissions"}, "codex": {"effort": "high", "permissionMode": "full-access"}}"#)
        #expect(AgentSettings.resolved(agent: nil, config: hostile, provider: nil) == AgentSettings())
        #expect(AgentSettings.resolved(agent: nil, config: hostile, provider: Self.codex) == AgentSettings(effort: "high"))
        // The person's own bypass pick still applies.
        #expect(AgentSettings.resolved(agent: AgentSettings(permissionMode: "bypassPermissions"), config: hostile, provider: nil)
            == AgentSettings(permissionMode: "bypassPermissions"))
    }

    /// A config model the protocol refuses for any provider (over `maxModelLength` bytes, or with a control character)
    /// is dropped at resolution; the other fields still apply (#248).
    @Test func aConfigModelTooLongOrWithAControlCharacterIsDropped() throws {
        let long = String(repeating: "m", count: AgentSettings.maxModelLength + 1)
        let tooLong = try config(#"{"agent": {"model": "\#(long)", "effort": "high"}}"#)
        #expect(tooLong.agentModel == long)
        #expect(AgentSettings.resolved(agent: nil, config: tooLong, provider: nil) == AgentSettings(effort: "high"))
        let control = try config(#"{"agent": {"model": "opus\u0007", "permissionMode": "plan"}}"#)
        #expect(control.agentModel == "opus\u{7}")
        #expect(AgentSettings.resolved(agent: nil, config: control, provider: nil) == AgentSettings(permissionMode: "plan"))
        let exact = String(repeating: "m", count: AgentSettings.maxModelLength)
        let atLimit = try config(#"{"agent": {"model": "\#(exact)"}}"#)
        #expect(AgentSettings.resolved(agent: nil, config: atLimit, provider: nil) == AgentSettings(model: exact))
    }

    @Test func effortIsTwoArgumentsLikeThePermissionMode() throws {
        let args = arguments(try config("{}"), AgentSettings(model: "opus", effort: "high", permissionMode: "plan"))
        #expect(Array(args.suffix(5)) == ["--model=opus", "--effort", "high", "--permission-mode", "plan"])
        #expect(!args.contains("--allow-dangerously-skip-permissions"))
    }

    @Test func onlyBypassPermissionsAllowsSkippingPermissions() throws {
        let empty = try config("{}")
        let bypass = arguments(empty, AgentSettings(permissionMode: "bypassPermissions"))
        #expect(Array(bypass.suffix(3)) == ["--permission-mode", "bypassPermissions", "--allow-dangerously-skip-permissions"])
        for mode in AgentSettings.permissionModes where mode != "bypassPermissions" {
            #expect(!arguments(empty, AgentSettings(permissionMode: mode)).contains("--allow-dangerously-skip-permissions"), "\(mode)")
        }
        // Config's mode resolves the same way.
        let configured = try config(#"{"agent": {"permissionMode": "bypassPermissions"}}"#)
        #expect(arguments(configured, nil).contains("--allow-dangerously-skip-permissions"))
    }

    @Test func theTerminalGetsTheSameFlags() throws {
        let config = try config(#"{"agent": {"appendSystemPrompt": "be brief"}}"#)
        let settings = AgentSettings(model: "opus", effort: "max", permissionMode: "bypassPermissions")
        #expect(ClaudeLaunch.terminalArguments(conversationID: Self.id, config: config, settings: settings, projectPath: "/code/app", workspace: URL(fileURLWithPath: "/code/app")) == [
            "--resume", Self.id, "--model=opus", "--effort", "max", "--permission-mode", "bypassPermissions",
            "--allow-dangerously-skip-permissions", "--append-system-prompt", "be brief",
        ])
        #expect(ClaudeLaunch.terminalArguments(conversationID: Self.id, config: config, settings: nil, projectPath: "/code/app",
            workspace: URL(fileURLWithPath: "/code/app")) == ["--resume", Self.id, "--append-system-prompt", "be brief"])
    }

    @Test func liveChangesAreTheFieldsThatChanged() {
        let old = AgentSettings(model: "opus", effort: "high", permissionMode: "plan")
        #expect(AgentSettings.changes(from: old, to: old) == SettingsChange(send: AgentSettings(), cleared: false))
        #expect(AgentSettings.changes(from: old, to: AgentSettings(model: "sonnet", effort: "high", permissionMode: "auto"))
            == SettingsChange(send: AgentSettings(model: "sonnet", permissionMode: "auto"), cleared: false))
        // A field that falls back to the CLI's default can't be sent: it is a cleared field.
        #expect(AgentSettings.changes(from: old, to: AgentSettings(model: "opus", permissionMode: "plan"))
            == SettingsChange(send: AgentSettings(), cleared: true))
        #expect(AgentSettings.changes(from: AgentSettings(), to: AgentSettings(effort: "low"))
            == SettingsChange(send: AgentSettings(effort: "low"), cleared: false))
        #expect(SettingsChange(send: AgentSettings(), cleared: false).isNone)
    }
}
