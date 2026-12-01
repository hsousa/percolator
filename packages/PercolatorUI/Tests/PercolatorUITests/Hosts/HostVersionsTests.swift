import Testing
import PercolatorClient
import PercolatorProtocol
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct HostVersionsTests {
    private let app = AppVersion(short: "26.4", build: "12")

    @Test func aConnectedHostShowsBothSides() {
        let line = HostVersions.line(
            hostName: "Studio", connection: .connected(daemonVersion: "26.3"), hostProtocol: 163, app: app, appProtocol: 164, device: "Mac")
        #expect(line == "Studio: Percolator 26.3, protocol 163 · this Mac: 26.4 (12), protocol 164")
    }

    @Test func aHostNotConnectedShowsNone() {
        #expect(HostVersions.line(hostName: "S", connection: .connecting, hostProtocol: 163, app: app, device: "Mac") == nil)
        #expect(HostVersions.line(hostName: "S", connection: .connected(daemonVersion: "1"), hostProtocol: nil, app: app, device: "Mac") == nil)
    }

    @Test func theWindowCopyFollowsTheFloor() {
        #expect(HostVersions.window(ProtocolWindow(current: 163, minimumPeer: 163)) == "Connects to hosts at protocol 163.")
        #expect(HostVersions.window(ProtocolWindow(current: 170, minimumPeer: 165))
            == "Connects to hosts at protocol 165 or newer that still accept 170.")
    }
}
