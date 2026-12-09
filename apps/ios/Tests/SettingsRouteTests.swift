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
        #expect(IOSSettingsRoute.projectSimulatorServices(Self.studio, Self.site).path
            == [.host(Self.studio), .project(Self.studio, Self.site), .projectSimulatorServices(Self.studio, Self.site)])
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
