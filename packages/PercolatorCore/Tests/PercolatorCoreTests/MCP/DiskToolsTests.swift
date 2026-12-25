import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorMCPKit
@testable import PercolatorCore

/// `disk_usage` / `disk_prune` (#810, ADR 0018) over `FakeToolContext`: arguments, and the text the agent reads.
@Suite(.timeLimit(.minutes(1))) struct DiskToolsTests {
    static let diskToolNames = ["disk_usage", "disk_prune"]
    static let project = ProjectID(host: FakeToolContext.host, local: "p")

    static func call(_ context: FakeToolContext, _ name: String, _ arguments: String = "{}") async -> (text: String?, isError: Bool?) {
        let harness = MCPHarness(registry: .disk(), context: context)
        let result = await harness.callTool(id: 1, name, arguments: arguments)
        await harness.finish()
        return result
    }

    @Test func theRegistryServesBothWithStrictSchemas() async throws {
        #expect(ToolRegistry.disk().tools.map(\.name) == Self.diskToolNames)
        let harness = MCPHarness(registry: .disk(), context: FakeToolContext())
        let tools = try #require(await harness.call(id: 1, method: "tools/list")?["result"]?["tools"]?.arrayValue)
        for tool in tools { #expect(tool["inputSchema"]?["additionalProperties"] == .bool(false)) }
        let prune = try #require(tools.first { $0["name"] == .string("disk_prune") })
        #expect(prune["inputSchema"]?["properties"]?["dry_run"]?["type"] == .string("boolean"))
        #expect(prune["description"]?.stringValue?.contains("never as a routine step") == true)
        await harness.finish()
    }

    @Test func usageDescribesTheCheckoutItsMatchesAndTheVolume() async {
        let context = FakeToolContext()
        await context.setDisk(usage: DiskUsage(
            projectID: Self.project, scannedAt: Date(timeIntervalSince1970: 0),
            volumes: [DiskVolumeUsage(path: "/", freeBytes: 2_000_000_000, totalBytes: 9_000_000_000, lowSpaceBytes: 5_000_000_000)],
            checkouts: [DiskCheckoutUsage(
                path: "/w/snout", sessionIDs: [FakeToolContext.sessionID], slot: nil, worktreeBytes: 3_000_000,
                derivedDataBytes: 4_000_000, simulatorBytes: 0, disposableBytes: 1_000_000, disposablePaths: [".build", "results/a\nb"])]
        ))

        let result = await Self.call(context, "disk_usage")

        #expect(result.isError == false)
        let text = result.text ?? ""
        #expect(text.contains("This session's checkout /w/snout:"), "\(text)")
        #expect(text.contains("Xcode DerivedData: 4 MB"), "\(text)")
        #expect(text.contains("a disk_prune would delete 1 MB:\n  .build\n  results/a b"), "a file name never breaks a line: \(text)")
        #expect(text.contains("BELOW the low-space threshold 5 GB"), "\(text)")
        #expect(await context.diskUsageCalls == 1)
    }

    @Test func usageSaysWhenNothingIsDisposableAndTheMonitorIsOff() async {
        let context = FakeToolContext()
        await context.setDisk(usage: DiskUsage(
            projectID: Self.project, scannedAt: Date(timeIntervalSince1970: 0),
            volumes: [DiskVolumeUsage(path: "/", freeBytes: 9, totalBytes: 10)],
            checkouts: [DiskCheckoutUsage(
                path: "/w", sessionIDs: [], slot: nil, worktreeBytes: 0, derivedDataBytes: 0, simulatorBytes: 0, disposableBytes: 0,
                disposablePaths: [])]
        ))
        let text = await Self.call(context, "disk_usage").text ?? ""
        #expect(text.contains("declared disposable: nothing to delete now"), "\(text)")
        #expect(text.contains("the low-space monitor is off"), "\(text)")
        // No list at all: no rules, or the daemon couldn't tell what is in use. Never "nothing to delete".
        var unknown = await context.diskUsageAnswer
        unknown.checkouts[0].disposablePaths = nil
        await context.setDisk(usage: unknown)
        let unknownText = await Self.call(context, "disk_usage").text ?? ""
        #expect(unknownText.contains("declared disposable: unknown"), "\(unknownText)")
        #expect(!unknownText.contains("nothing to delete now"), "\(unknownText)")
        #expect(!unknownText.contains("VM test results"), "\(unknownText)")
        unknown.checkouts[0].vmResultsNotIgnored = true
        await context.setDisk(usage: unknown)
        let noted = await Self.call(context, "disk_usage").text ?? ""
        #expect(noted.contains("old VM test results in .build/xcslot-vm/results stay: git doesn't ignore .build/"), "\(noted)")
    }

    @Test func pruneDefaultsToARealRunAndListsWhatWent() async {
        let context = FakeToolContext()
        let paths = (0..<DiskReclaimEntry.maxPaths).map { "results/r\($0)" }
        await context.setDisk(prune: DiskReclaimResult(
            projectID: Self.project, dryRun: false,
            entries: [DiskReclaimEntry(item: DiskReclaimItem(kind: .automatic), bytes: 2_000_000, outcome: .removed, paths: paths)],
            freedBytes: 2_000_000))

        let text = await Self.call(context, "disk_prune").text ?? ""

        #expect(await context.pruneCalls == [false])
        #expect(text.hasPrefix("Deleted 2 MB from this session's checkout:\n  results/r0\n"), "\(text)")
        #expect(text.hasSuffix("(the first \(DiskReclaimEntry.maxPaths) shown; there may be more)"), "\(text)")
    }

    @Test func aDryRunAsksForOneAndSaysWhatWouldGo() async {
        let context = FakeToolContext()
        await context.setDisk(prune: DiskReclaimResult(
            projectID: Self.project, dryRun: true,
            entries: [DiskReclaimEntry(item: DiskReclaimItem(kind: .automatic), bytes: 1_000_000, outcome: .candidate, paths: ["x"])],
            freedBytes: 0))
        let text = await Self.call(context, "disk_prune", #"{"dry_run": true}"#).text ?? ""
        #expect(await context.pruneCalls == [true])
        #expect(text == "A prune would delete 1 MB from this session's checkout:\n  x")
    }

    @Test func aSkippedPruneGivesTheDaemonsReason() async {
        let context = FakeToolContext()
        await context.setDisk(prune: DiskReclaimResult(
            projectID: Self.project, dryRun: false,
            entries: [DiskReclaimEntry(item: DiskReclaimItem(kind: .automatic), bytes: 0, outcome: .skipped, reason: "A build is running in it")],
            freedBytes: 0))
        #expect(await Self.call(context, "disk_prune").text == "Nothing deleted: A build is running in it.")
        await context.setDisk(prune: DiskReclaimResult(projectID: Self.project, dryRun: false, entries: [], freedBytes: 0))
        #expect(await Self.call(context, "disk_prune").text == "Nothing to delete now.")
    }

    @Test func badArgumentsSendNothing() async {
        let context = FakeToolContext()
        let unknown = await Self.call(context, "disk_prune", #"{"everything": true}"#)
        #expect(unknown.isError == true && unknown.text?.contains("Unknown argument") == true)
        let wrongType = await Self.call(context, "disk_prune", #"{"dry_run": "yes"}"#)
        #expect(wrongType.isError == true && wrongType.text == "dry_run must be true or false")
        let usage = await Self.call(context, "disk_usage", #"{"refresh": true}"#)
        #expect(usage.isError == true)
        #expect(await context.pruneCalls.isEmpty)
        #expect(await context.diskUsageCalls == 0)
    }

    @Test func aDaemonRefusalIsTheToolsError() async {
        let context = FakeToolContext()
        await context.fail(with: ProtocolError(code: .invalidRequest, message: "disk.reclaim is not allowed for this tool"))
        let result = await Self.call(context, "disk_prune")
        #expect(result.isError == true)
        #expect(result.text == "disk.reclaim is not allowed for this tool")
    }

    @Test func anUnavailableContextFailsBothNamingTheVariable() async {
        let harness = MCPHarness(registry: .disk(), context: MCPLaunch.context(environment: [:]))
        for (id, name) in Self.diskToolNames.enumerated() {
            let result = await harness.callTool(id: id + 1, name)
            #expect(result.isError == true, "\(name)")
            #expect(result.text?.contains("PERCOLATOR_MCP_") == true, "\(name): \(result.text ?? "")")
        }
        await harness.finish()
    }

    @Test func theLaunchHintNamesBothAndTheInstructionsSayWhen() {
        for name in Self.diskToolNames { #expect(McpServerLaunch.toolsHint(landing: LandingText.launch(nil)).contains("`\(name)`"), "\(name)") }
        #expect(MCPServer.instructions.contains(".running"))
        #expect(MCPServer.instructions.contains("disk_prune"))
    }
}
