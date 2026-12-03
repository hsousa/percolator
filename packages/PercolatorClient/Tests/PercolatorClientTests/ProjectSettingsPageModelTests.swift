import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorClient

/// The iOS project settings page's header and Project section (#1099).
@Suite(.timeLimit(.minutes(1))) struct ProjectSettingsPageModelTests {
    @Test func aGitProjectShowsItsHostPathAndWorktreeCounts() {
        var project = Fixtures.project("website")
        project.worktreePool = WorktreePoolCounts(free: 2, held: 1)
        let model = ProjectSettingsPageModel(project: project, hostName: "Studio")
        #expect(model.title == "website")
        #expect(model.hostName == "Studio")
        #expect(model.location == "/tmp/website")
        #expect(model.repository == "Git · 1 held · 2 free")
    }

    @Test func aGitProjectWithoutCountsReadsZero() {
        let model = ProjectSettingsPageModel(project: Fixtures.project("website"), hostName: "Studio")
        #expect(model.repository == "Git · 0 held · 0 free")
    }

    @Test func aFolderOutsideGitSaysSo() {
        var project = Fixtures.project("notes")
        project.isGitRepository = false
        let model = ProjectSettingsPageModel(project: project, hostName: "Studio")
        #expect(model.repository == "Folder")
    }
}
