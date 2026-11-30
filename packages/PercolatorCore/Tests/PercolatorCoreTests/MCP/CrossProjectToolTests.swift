import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorMCPKit
@testable import PercolatorCore

/// #1132 (ADR 0034): `session_create` and `session_plan` items take `project` (an id or a name as `session_list` prints
/// it); the kit resolves it from `session.list`'s projects. `session_list` prints every project.
@Suite(.timeLimit(.minutes(1))) struct CrossProjectToolTests {
    private static let host = HostID(rawValue: "test")
    private static let snout = ProjectDigest(id: ProjectID(host: host, local: "p-snout"), name: "snout")
    private static let relay = ProjectDigest(id: ProjectID(host: host, local: "p-relay"), name: "Push Relay")
    private static let relayCopy = ProjectDigest(id: ProjectID(host: host, local: "p-relay-2"), name: "push relay")

    private static func context(_ projects: [ProjectDigest]? = [snout, relay]) async -> FakeToolContext {
        let context = FakeToolContext()
        await context.setProjectsAnswer(projects)
        return context
    }

    private static func call(_ context: FakeToolContext, _ tool: String, _ arguments: String) async -> (text: String?, isError: Bool?) {
        let harness = MCPHarness(context: context)
        let result = await harness.callTool(id: 1, tool, arguments: arguments)
        await harness.finish()
        return result
    }

    @Test func aCreateNamingAProjectCaseInsensitivelySendsItsID() async throws {
        let context = await Self.context()
        let result = await Self.call(context, "session_create", #"{"prompt": "build it", "project": " push relay "}"#)
        #expect(result.isError == false, "\(result.text ?? "")")
        #expect(await context.workspaceCalls == [
            .list, .spawn(prompt: "build it", base: nil, projectRoot: nil, provider: nil, model: nil, effort: nil, project: Self.relay.id),
        ])
    }

    @Test func anExactIDWinsOverAName() async throws {
        let named = ProjectDigest(id: ProjectID(host: Self.host, local: "p-x"), name: "test:p-relay")
        let context = await Self.context([named, Self.relay])
        _ = await Self.call(context, "session_create", #"{"prompt": "a", "project": "test:p-relay"}"#)
        #expect(await context.workspaceCalls.last == .spawn(prompt: "a", base: nil, projectRoot: nil, provider: nil, model: nil, effort: nil, project: Self.relay.id))
    }

    @Test func anUnknownProjectIsAToolErrorListingTheChoicesAndSendsNothing() async throws {
        let context = await Self.context()
        let result = await Self.call(context, "session_create", #"{"prompt": "a", "project": "nope"}"#)
        #expect(result.isError == true)
        let text = result.text ?? ""
        #expect(text.contains("\"nope\"") && text.contains("snout (test:p-snout)") && text.contains("Push Relay (test:p-relay)"), "\(text)")
        #expect(await context.workspaceCalls == [.list])
    }

    @Test func anAmbiguousNameIsAToolErrorNamingEachMatch() async throws {
        let context = await Self.context([Self.snout, Self.relay, Self.relayCopy])
        let result = await Self.call(context, "session_create", #"{"prompt": "a", "project": "PUSH RELAY"}"#)
        #expect(result.isError == true)
        let text = result.text ?? ""
        #expect(text.contains("test:p-relay)") && text.contains("test:p-relay-2)") && !text.contains("snout"), "\(text)")
        #expect(await context.workspaceCalls == [.list])
    }

    @Test func anOlderDaemonThatListsNoProjectsIsAToolError() async throws {
        let context = await Self.context(nil)
        let result = await Self.call(context, "session_create", #"{"prompt": "a", "project": "snout"}"#)
        #expect(result.isError == true)
        #expect(await context.workspaceCalls == [.list])
    }

    @Test(arguments: [#"{"prompt": "a", "project": 3}"#, #"{"prompt": "a", "project": "a\nb"}"#])
    func aMalformedProjectSendsNothing(_ arguments: String) async throws {
        let context = await Self.context()
        #expect(await Self.call(context, "session_create", arguments).isError == true)
        #expect(await context.workspaceCalls.isEmpty)
    }

    @Test func noProjectListsNothingFirst() async throws {
        let context = await Self.context()
        _ = await Self.call(context, "session_create", #"{"prompt": "a", "project": "  "}"#)
        #expect(await context.workspaceCalls == [.spawn(prompt: "a", base: nil, projectRoot: nil, provider: nil, model: nil, effort: nil)])
    }

    @Test func planItemsResolveTheirProjectsWithOneList() async throws {
        let context = await Self.context()
        let result = await Self.call(context, "session_plan", #"{"summary": "s", "mode": "parallel", "sessions": [{"title": "a", "purpose": "p", "project": "push relay"}, {"title": "b", "purpose": "q"}, {"title": "c", "purpose": "r", "project": "test:p-snout"}]}"#)
        #expect(result.isError == false, "\(result.text ?? "")")
        #expect(await context.workspaceCalls == [.list, .plan(summary: "s", mode: .parallel, items: [
            SpawnPlanDraftItem(title: "a", purpose: "p", projectID: Self.relay.id),
            SpawnPlanDraftItem(title: "b", purpose: "q"),
            SpawnPlanDraftItem(title: "c", purpose: "r", projectID: Self.snout.id),
        ])])
    }

    @Test func aPlanItemNamingAnUnknownProjectSendsNoPlan() async throws {
        let context = await Self.context()
        let result = await Self.call(context, "session_plan", #"{"summary": "s", "mode": "parallel", "sessions": [{"title": "a", "purpose": "p", "project": "nope"}]}"#)
        #expect(result.isError == true)
        #expect(await context.workspaceCalls == [.list])
    }

    @Test func theListPrintsEveryProjectWithItsID() async throws {
        let context = await Self.context()
        let result = await Self.call(context, "session_list", "{}")
        let text = result.text ?? ""
        #expect(text.contains("Projects on this host:") && text.contains("test:p-snout \"snout\"") && text.contains("test:p-relay \"Push Relay\""), "\(text)")
    }

    @Test func theDescriptionsSayHowToNameAProject() throws {
        for tool in [WorkspaceTools.create, WorkspaceTools.plan] {
            #expect(tool.description.contains("session_list"), "\(tool.name)")
            #expect(tool.description.contains("project"), "\(tool.name)")
        }
        #expect(WorkspaceTools.list.description.contains("project"))
    }
}
