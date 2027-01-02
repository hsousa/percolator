import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorClient

/// What a project's settings say of where its name and icon come from (#1729).
@MainActor @Suite(.timeLimit(.minutes(1))) struct ProjectIdentitySourceTests {
    private func project(_ detected: ProjectDetection?, icon: ProjectSettingEntry? = nil) -> Project {
        var project = Fixtures.project()
        project.detected = detected
        project.settings = ProjectSettings(entries: icon.map { [.icon: $0] } ?? [:], sharedAvailable: true)
        return project
    }

    @Test(arguments: [
        (DetectedName(value: "A", file: "package.json", key: "productName"), "Automatic · From productName in package.json"),
        (DetectedName(value: "A", file: "App.xcodeproj", key: "INFOPLIST_KEY_CFBundleDisplayName"), "Automatic · From the display name in App.xcodeproj"),
        (DetectedName(value: "A", file: "App/Info.plist", key: "CFBundleDisplayName"), "Automatic · From the display name in App/Info.plist"),
        (DetectedName(value: "A"), "Automatic · From the folder’s name"),
    ])
    func anAutomaticNameSaysItsSource(name: DetectedName, text: String) {
        let source = ProjectIdentitySource.name(of: project(ProjectDetection(name: name)))
        #expect(source?.text == text)
        #expect(source?.offersAutomatic == false)
    }

    @Test func aNameThePersonGaveOffersAutomatic() {
        let source = ProjectIdentitySource.name(of: project(ProjectDetection()))
        #expect(source?.text == "Set by you")
        #expect(source?.offersAutomatic == true)
    }

    @Test func theIconFollowsTheDaemonsOrder() {
        let found = ProjectDetection(icon: DetectedIcon(path: "public/icon.svg", kind: .web))
        let star = ProjectSettingValue.icon(.symbol("star"))
        #expect(ProjectIdentitySource.icon(of: project(found))?.text == "Automatic · From public/icon.svg")
        #expect(ProjectIdentitySource.icon(of: project(ProjectDetection()))?.text == "Automatic · No icon found in the project")
        #expect(ProjectIdentitySource.icon(of: project(found, icon: ProjectSettingEntry(inherited: star)))?.kind == .automatic)
        let shared = ProjectIdentitySource.icon(of: project(found, icon: ProjectSettingEntry(shared: star)))
        #expect(shared?.text == "Shared with the repo · From .percolator.json")
        #expect(shared?.offersAutomatic == false)
        let own = ProjectIdentitySource.icon(of: project(found, icon: ProjectSettingEntry(user: star, shared: star)))
        #expect(own?.text == "Set by you")
        #expect(own?.offersAutomatic == true)
        #expect(ProjectIdentitySource.icon(of: project(found, icon: ProjectSettingEntry(user: star, userApplied: false)))?.kind == .automatic)
    }

    /// An older daemon doesn't say: nothing is claimed or offered.
    @Test func anOlderDaemonSaysNothing() {
        #expect(ProjectIdentitySource.name(of: project(nil)) == nil)
        #expect(ProjectIdentitySource.icon(of: project(nil)) == nil)
        #expect(ProjectIdentitySource.summary(of: project(nil)).isEmpty)
        #expect(ProjectIdentitySource.summary(of: project(ProjectDetection())) == ["Name: Set by you", "Icon: Automatic · No icon found in the project"])
    }

    @Test(.timeLimit(.minutes(1)))
    func goingBackToAutomaticAsksTheDaemon() async throws {
        let project = project(ProjectDetection())
        var reset = project
        reset.name = "Goose Alarm"
        reset.detected = ProjectDetection(name: DetectedName(value: "Goose Alarm"))
        let answer = reset
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [project])) { _ in .project(answer) }
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        #expect(try await store.resetProjectName(project.id) == answer)
        #expect(store.projects.first?.name == "Goose Alarm")
        try await store.resetIcon(project.id)
        #expect(link.intents.contains(.projectResetName(ProjectTarget(projectID: project.id))))
        let writes = link.intents.compactMap { if case .projectUpdateSetting(let params) = $0 { params } else { nil } }
        #expect(writes.map(\.key) == [.icon])
        #expect(writes.first?.user == .remove && writes.first?.shared == nil)
        await store.stop()
    }
}
