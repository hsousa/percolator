import Foundation
@testable import PercolatorClient
@testable import PercolatorCore
import PercolatorProtocol
@testable import PercolatorUIHarnessKit
import Testing

/// `FixtureSpec.projectRequest` (#1732): the root session's agent asks for a project, and the request waits for the app.
@Suite(.timeLimit(.minutes(2))) struct FixtureProjectRequestTests {
    @Test func theRootsAgentsRequestWaits() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let fleet = try FixtureFleetTests.fleet(root: temp.url)
        let info = try await fleet.start(FixtureSpec(
            project: "app", fakeClaudeTurn: .text, folders: ["other"],
            projectRequest: .init(url: "https://git.test/acme/other", reason: "The fix belongs there.")))
        let checks: Result<ProjectRequest?, any Error>
        do {
            let daemon = try #require(await fleet.daemon(info.id))
            let (client, welcome) = try await DaemonClient.connect(socketPath: await daemon.socket, clientKind: .test)
            checks = .success(welcome.snapshot.sessions.first { $0.id.description == info.sessions[0].id }?.projectRequests?.first)
            await client.close()
        } catch {
            checks = .failure(error)
        }
        #expect(await fleet.stop(info.id))
        let request = try #require(try checks.get())
        #expect(request.kind == .clone && request.url == "https://git.test/acme/other" && request.isPending)
        #expect(request.reason == "The fix belongs there.")
    }

    @Test func aSpecThatCannotAskIsRefused() {
        let ask = FixtureSpec.ProjectAsk(name: "moon", reason: "why")
        #expect(FixtureSpec(projectRequest: ask).problem?.contains("fakeClaudeTurn") == true)
        #expect(FixtureSpec(fakeClaudeTurn: .text, projectRequest: ask).problem == nil)
        #expect(FixtureSpec(fakeClaudeTurn: .text, projectRequest: .init(reason: "why")).problem != nil)
        #expect(FixtureSpec(fakeClaudeTurn: .text, projectRequest: .init(folder: "nowhere", reason: "why")).problem != nil)
        #expect(FixtureSpec(fakeClaudeTurn: .text, folders: ["other"], projectRequest: .init(folder: "other", reason: "why")).problem == nil)
    }
}
