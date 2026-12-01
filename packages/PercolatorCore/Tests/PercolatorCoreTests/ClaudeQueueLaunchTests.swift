import Foundation
import Testing
@testable import PercolatorCore

/// Claude launches where builds queue (xcslot shims first on PATH) get a Bash timeout as long as the queue's max wait and
/// a hint not to kill and retry a queued run (#1008).
@Suite(.timeLimit(.minutes(1))) struct ClaudeQueueLaunchTests {
    static let shims = "/home/.percolator/xcslot/shims"
    static let shimmed = ["PATH": "\(shims):/usr/bin:/bin", ZshWrapper.shimsKey: shims]

    func launch(base: [String: String], json: String = "{}", mcpHint: String? = nil) throws -> ProcessConfiguration {
        let config = ResolvedConfig(try JSONDecoder().decode(PercolatorConfig.self, from: Data(json.utf8)))
        let mcp = mcpHint.map { ClaudeMcpConfig(file: URL(fileURLWithPath: "/tmp/mcp.json"), hint: $0, serverName: "percolator") }
        return ClaudeLaunch.configuration(
            binary: URL(fileURLWithPath: "/bin/claude"), conversationID: "00000000-0000-4000-8000-000000000001", resume: false,
            config: config, settings: nil, projectPath: "/p", workspace: URL(fileURLWithPath: "/p"), baseEnvironment: base, mcp: mcp
        )
    }

    func appended(_ launch: ProcessConfiguration) -> String? {
        launch.arguments.firstIndex(of: "--append-system-prompt").map { launch.arguments[$0 + 1] }
    }

    @Test func shimmedLaunchesGetTheQueueTimeoutAndHint() throws {
        let launch = try launch(base: Self.shimmed)
        #expect(launch.environment[ClaudeLaunch.bashMaxTimeoutVariable] == "3600000")
        #expect(launch.environment["BASH_DEFAULT_TIMEOUT_MS"] == nil, "a hung command still ends at Claude's default")
        #expect(appended(launch) == ClaudeLaunch.queueHint)
    }

    @Test func theHintFollowsThePersonsTextAndTheToolsHint() throws {
        let launch = try launch(base: Self.shimmed, json: #"{"agent": {"appendSystemPrompt": "be brief"}}"#, mcpHint: "tools")
        #expect(appended(launch) == "be brief\n\ntools\n\n" + ClaudeLaunch.queueHint)
    }

    @Test(arguments: [
        [String: String](),
        ["PATH": "/usr/bin:/bin"],
        ["PATH": "\(shims):/usr/bin", ZshWrapper.shimsKey: ""],
    ])
    func unshimmedLaunchesAreUnchanged(_ base: [String: String]) throws {
        let launch = try launch(base: base)
        #expect(launch.environment[ClaudeLaunch.bashMaxTimeoutVariable] == nil)
        #expect(appended(launch) == nil)
    }

    /// A PATH from config replaces the shimmed one, but the zsh wrapper (`PERCOLATOR_SHIMS_DIR`) puts the shims back first
    /// in every shell the Bash tool starts: builds still queue.
    @Test func aPATHFromConfigStillQueues() throws {
        let launch = try launch(base: Self.shimmed, json: #"{"env": {"PATH": "/usr/bin:/bin"}}"#)
        #expect(launch.environment[ClaudeLaunch.bashMaxTimeoutVariable] == "3600000")
        #expect(appended(launch) == ClaudeLaunch.queueHint)
    }

    @Test func configCanTurnItOffByClearingTheShimsDir() throws {
        let launch = try launch(base: Self.shimmed, json: #"{"env": {"PERCOLATOR_SHIMS_DIR": ""}}"#)
        #expect(launch.environment[ClaudeLaunch.bashMaxTimeoutVariable] == nil)
        #expect(appended(launch) == nil)
    }

    @Test(arguments: [
        (Self.shimmed.merging([ClaudeLaunch.bashMaxTimeoutVariable: "60000"]) { $1 }, "{}"),
        (Self.shimmed, #"{"agent": {"env": {"BASH_MAX_TIMEOUT_MS": "60000"}}}"#),
    ])
    func thePersonsOwnTimeoutWins(_ base: [String: String], _ json: String) throws {
        let launch = try launch(base: base, json: json)
        #expect(launch.environment[ClaudeLaunch.bashMaxTimeoutVariable] == "60000")
        #expect(appended(launch) == ClaudeLaunch.queueHint)
    }
}
