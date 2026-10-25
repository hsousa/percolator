import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// Launch flags from the resolved settings: the agent's pick over the project's defaults over config, per field (#139).
@Suite struct AgentSettingsLaunchTests {
    static let id = "00000000-0000-4000-8000-000000000001"

    func config(_ json: String) throws -> ResolvedConfig {
        ResolvedConfig(try JSONDecoder().decode(PercolatorConfig.self, from: Data(json.utf8)))
    }

    func arguments(_ config: ResolvedConfig, _ settings: AgentSettings?) -> [String] {
        ClaudeLaunch.configuration(
            binary: URL(fileURLWithPath: "/bin/claude"), claudeSessionID: Self.id, resume: false, config: config, settings: settings,
            projectPath: "/code/app", workspace: URL(fileURLWithPath: "/code/app"), baseEnvironment: [:]
        ).arguments
    }

    @Test func noSettingsKeepsTodaysArguments() throws {
        let config = try config(#"{"agent": {"model": "opus", "permissionMode": "acceptEdits", "appendSystemPrompt": "be brief"}}"#)
        let today = ClaudeLaunch.baseArguments + [
            "--session-id", Self.id, "--model=opus", "--permission-mode", "acceptEdits", "--append-system-prompt", "be brief",
        ]
        #expect(arguments(config, nil) == today)
        #expect(arguments(config, AgentSettings.resolved(agent: nil, project: nil, config: config)) == today)
        let empty = try self.config("{}")
        #expect(arguments(empty, AgentSettings.resolved(agent: AgentSettings(), project: AgentSettings(), config: empty))
            == ClaudeLaunch.baseArguments + ["--session-id", Self.id])
    }

    @Test func resolutionIsAgentThenProjectThenConfigPerField() throws {
        let config = try config(#"{"agent": {"model": "haiku", "permissionMode": "plan"}}"#)
        #expect(AgentSettings.resolved(agent: nil, project: nil, config: config) == AgentSettings(model: "haiku", permissionMode: "plan"))
        let project = AgentSettings(model: "sonnet", effort: "high")
        #expect(AgentSettings.resolved(agent: nil, project: project, config: config)
            == AgentSettings(model: "sonnet", effort: "high", permissionMode: "plan"))
        let agent = AgentSettings(model: "opus")
        #expect(AgentSettings.resolved(agent: agent, project: project, config: config)
            == AgentSettings(model: "opus", effort: "high", permissionMode: "plan"))
        #expect(AgentSettings.resolved(agent: AgentSettings(permissionMode: "auto"), project: nil, config: try self.config("{}"))
            == AgentSettings(permissionMode: "auto"))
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
        #expect(ClaudeLaunch.terminalArguments(claudeSessionID: Self.id, config: config, settings: settings, projectPath: "/code/app") == [
            "--resume", Self.id, "--model=opus", "--effort", "max", "--permission-mode", "bypassPermissions",
            "--allow-dangerously-skip-permissions", "--append-system-prompt", "be brief",
        ])
        #expect(ClaudeLaunch.terminalArguments(claudeSessionID: Self.id, config: config, settings: nil, projectPath: "/code/app")
            == ["--resume", Self.id, "--append-system-prompt", "be brief"])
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
