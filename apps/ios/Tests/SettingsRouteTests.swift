import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorCompanion

/// The Settings sheet's pages (#1099): host and project pages pushed on one stack, dropped with their host.
@MainActor @Suite(.timeLimit(.minutes(1))) struct SettingsRouteTests {
    static let studio = HostRef.remote("h-studio")
    static let air = HostRef.remote("h-air")
    static let site = ProjectID(host: HostID(rawValue: "studio"), local: "site")

    @Test func aHostPageIsPushedAlone() {
        #expect(IOSSettingsRoute.host(Self.studio).path == [.host(Self.studio)])
    }

    /// Back from a project's settings lands on its host's page, not the top.
    @Test func aProjectPageSitsOnItsHostPage() {
        #expect(IOSSettingsRoute.project(Self.studio, Self.site).path == [.host(Self.studio), .project(Self.studio, Self.site)])
    }

    @Test func simulatorServicesSitOnTheirSettingsPage() {
        #expect(IOSSettingsRoute.hostSimulatorServices(Self.studio).path == [.host(Self.studio), .hostSimulatorServices(Self.studio)])
        #expect(IOSSettingsRoute.projectEditor(Self.studio, Self.site).path
            == [.host(Self.studio), .project(Self.studio, Self.site), .projectEditor(Self.studio, Self.site)])
        #expect(IOSSettingsRoute.projectSimulatorServices(Self.studio, Self.site).path
            == [.host(Self.studio), .project(Self.studio, Self.site), .projectSimulatorServices(Self.studio, Self.site)])
    }

    /// #1429: a host panel's page sits on the host's Panels, a project panel's on the project's.
    @Test func panelPagesSitOnTheirPanelsList() {
        #expect(IOSSettingsRoute.hostPanels(Self.studio).path == [.host(Self.studio), .hostPanels(Self.studio)])
        #expect(IOSSettingsRoute.panel(Self.studio, .host, name: "prs").path
            == [.host(Self.studio), .hostPanels(Self.studio), .panel(Self.studio, .host, name: "prs")])
        #expect(IOSSettingsRoute.panel(Self.studio, .project(Self.site), name: "prs").path == [
            .host(Self.studio), .project(Self.studio, Self.site), .projectPanels(Self.studio, Self.site),
            .panel(Self.studio, .project(Self.site), name: "prs"),
        ])
        #expect(IOSSettingsRoute.kept(IOSSettingsRoute.panel(Self.studio, .project(Self.site), name: "prs").path, hosts: [Self.air]).isEmpty)
    }

    /// #1516: a host panel's page in a project goes back to that project's list, and isn't the page of its own panel.
    @Test func aHostPanelsProjectPageSitsOnTheProjectsPanels() {
        let page = IOSSettingsRoute.panel(Self.studio, .hostPanel(in: Self.site), name: "prs")
        #expect(page.path == [.host(Self.studio), .project(Self.studio, Self.site), .projectPanels(Self.studio, Self.site), page])
        #expect(page != .panel(Self.studio, .project(Self.site), name: "prs") && page.host == Self.studio)
    }

    /// Unpaired (or gone): its pages and everything pushed above them leave the stack.
    @Test func anUnpairedHostsPagesLeaveTheStack() {
        let path = IOSSettingsRoute.project(Self.studio, Self.site).path
        #expect(IOSSettingsRoute.kept(path, hosts: [Self.studio, Self.air]) == path)
        #expect(IOSSettingsRoute.kept(path, hosts: [Self.air]).isEmpty)
        #expect(IOSSettingsRoute.kept([.host(Self.air), .host(Self.studio)], hosts: [Self.studio]).isEmpty, "nothing above a gone page stays")
        #expect(IOSSettingsRoute.kept([.host(Self.studio), .host(Self.air)], hosts: [Self.studio]) == [.host(Self.studio)])
    }
}
