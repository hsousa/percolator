import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// #1730: `disk.disposable` as a project setting: what the files hold, what a broken file shows, and a project outside git.
/// Scopes and refusals: `ProjectSettingsToolRequestTests`.
@Suite(.timeLimit(.minutes(1))) struct CleanupRulesSettingTests {
    private func repoProject(_ f: ManagerFixture, shared: String? = nil) async throws -> Project {
        if let shared { try GitFixture.write(shared, to: ConfigLoader.repositoryFileName, in: f.repo) }
        try GitFixture.write(".percolator.local.json\n", to: ".gitignore", in: f.repo)
        try await GitFixture.commitAll("setup", in: f.repo)
        return try await f.manager.addProject(path: f.repo.path)
    }

    /// Only the members set are written, and the rest of the file, comments included, stays.
    @Test func aWriteKeepsTheRestOfTheFile() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await repoProject(f, shared: "{\n  // ours\n  \"disk\": {\"disposable\": [{\"glob\": \"old/*\", \"keep\": 1}]},\n  \"version\": 1\n}\n")
        _ = try await f.update(project, .disposable, shared: .set(.rules([
            DisposableRule(glob: "out/*", keep: 5), DisposableRule(glob: "tmp/*", olderThanDays: 3),
        ])))
        let file = f.repo.appending(path: ConfigLoader.repositoryFileName)
        let text = try #require(ManagerFixture.text(file))
        #expect(text.contains("// ours") && !text.contains("old/*"), "\(text)")
        let disk = try #require(ManagerFixture.json(f.repo.appending(path: ConfigLoader.repositoryFileName))?["disk"] as? [String: Any])
        let rules = try #require(disk["disposable"] as? [[String: Any]])
        #expect(rules.map { $0.keys.sorted() } == [["glob", "keep"], ["glob", "olderThanDays"]])
        #expect(rules.map { $0["glob"] as? String } == ["out/*", "tmp/*"])
    }

    /// What the settings show is what a sweep applies: the rules the loader refuses are left out.
    @Test func aHandWrittenFileShowsOnlyTheRulesThatApply() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await repoProject(f, shared: #"{"disk": {"disposable": [{"glob": "/abs", "keep": 1}, {"glob": "ok/*", "keep": 1}]}}"#)
        #expect(project.settings?[.disposable].shared == .rules([DisposableRule(glob: "ok/*", keep: 1)]))
    }

    @Test func aProjectOutsideGitHasNoCleanupRules() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let plain = f.temp.url.appending(path: "plain", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: plain, withIntermediateDirectories: true)
        let project = try await f.manager.addProject(path: plain.path)
        #expect(project.settings?.entries[.disposable] == nil)
        await #expect { try await f.update(project, .disposable, user: .set(.rules([DisposableRule(glob: "a", keep: 1)]))) } throws: {
            ($0 as? ProtocolError)?.code == .invalidRequest && ($0 as? ProtocolError)?.message.contains("isn't a git repository") == true
        }
    }
}
