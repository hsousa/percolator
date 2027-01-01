import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// What a folder that is risky as a project says (#544).
@MainActor @Suite(.timeLimit(.minutes(1))) struct FolderRiskTextTests {
    @Test(arguments: [
        (FolderRisk.home, "This is the whole home folder.",
         "Agents in this project could read and change everything in it, including other projects and private files."),
        (.aboveHome, "This folder contains the home folder.",
         "Agents in this project could read and change everything in it, including other projects and private files."),
        (.iCloud, "This folder syncs with iCloud.", "Agents’ edits are uploaded as they work, and syncing can cause conflicts or slow builds."),
    ])
    func eachRiskSaysWhatItIsAndMeans(risk: FolderRisk, title: String, consequence: String) {
        let text = FolderRiskText(risk)
        #expect(text?.title == title && text?.consequence == consequence)
        #expect(FolderRiskNote(risk: risk, accessibilityID: "x")?.text == text)
    }

    @Test func noRiskAndOneFromANewerDaemonShowNothing() {
        #expect(FolderRiskText(.unknown) == nil)
        #expect(FolderRiskNote(risk: .unknown, accessibilityID: "x") == nil)
        #expect(FolderRiskNote(risk: nil, accessibilityID: "x") == nil)
    }

    /// Adding stays one step.
    @Test func aRiskyFolderIsAddedWithoutAnotherQuestion() async {
        let host = HostID(rawValue: "mac")
        var added: [String] = []
        let draft = AddProjectDraft(
            hostName: "Studio", isLocal: false,
            placement: ProjectPlacement(spaces: { [] }, suggested: { nil }, defaultFolder: { _ in throw CancellationError() }),
            browse: { _, _ in
                HostDirectory(
                    path: "/Users", home: "/Users/me", parent: "/", entries: [HostEntry(name: "me", risk: .home)], places: [], projectFolders: [],
                    risk: .aboveHome)
            },
            add: { path, _ in
                added.append(path)
                return Project(id: ProjectID(host: host, local: path), name: "me", path: path, isGitRepository: false)
            },
            existing: { _ in nil })
        await draft.start()
        #expect(draft.browser.risk == .home && draft.canAdd)
        #expect(await draft.commit())
        #expect(added == ["/Users/me"])
    }
}
