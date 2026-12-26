import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// #1617: `sessions.issuePrompt` as a project setting: inherited built-in, layered writes, no trust gate, refusals.
@Suite(.timeLimit(.minutes(1))) struct IssuePromptSettingTests {
    private func repoProject(_ f: ManagerFixture) async throws -> Project {
        try GitFixture.write(".percolator.local.json\n", to: ".gitignore", in: f.repo)
        try await GitFixture.commitAll("setup", in: f.repo)
        return try await f.manager.addProject(path: f.repo.path)
    }

    @Test func eachLayerOverridesTheOneBelowAndASharedOneNeedsNoTrust() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await repoProject(f)
        let inherited = ProjectSettingEntry(inherited: .string(IssuePrompt.defaultTemplate))
        #expect(project.settings?[.issuePrompt] == inherited)
        var updated = try await f.update(project, .issuePrompt, shared: .set(.string("shared {n}")))
        #expect(updated.settings?[.issuePrompt].effective == .string("shared {n}"))
        #expect(updated.settings?[.issuePrompt].sharedApplied == true)
        updated = try await f.update(project, .issuePrompt, user: .set(.string("mine {n}")))
        #expect(updated.settings?[.issuePrompt].effective == .string("mine {n}"))
        updated = try await f.update(project, .issuePrompt, user: .set(.string("  ")))
        #expect(updated.settings?[.issuePrompt].effective == .string("shared {n}"), "a blank one is removed")
        updated = try await f.update(project, .issuePrompt, shared: .remove)
        #expect(updated.settings?[.issuePrompt] == inherited)
    }

    @Test func aWrongKindOrTooLongOneIsRefusedAndNothingIsWritten() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await repoProject(f)
        for value: ProjectSettingValue in [.int(1), .bool(true), .string(String(repeating: "x", count: IssuePrompt.maxTemplateBytes + 1))] {
            await #expect { try await f.update(project, .issuePrompt, user: .set(value)) } throws: {
                ($0 as? ProtocolError)?.code == .invalidRequest
            }
        }
        #expect(ManagerFixture.text(f.localFile) == nil)
    }
}
