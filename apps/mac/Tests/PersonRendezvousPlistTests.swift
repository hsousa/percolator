import Foundation
import PercolatorProtocol
import Testing
@testable import Percolator_Dev

/// The LaunchAgent declares the person rendezvous (ADR 0005, #489) and the app asks the same service. The kernel-side
/// signature check needs the registered agent: verified by hand (Core `Person/AGENTS.md`).
@Suite(.timeLimit(.minutes(1))) struct PersonRendezvousPlistTests {
    /// The plist `embed-daemon.sh` wrote into the app hosting these tests.
    static func plist() throws -> [String: Any] {
        let url = Bundle.main.bundleURL.appending(path: "Contents/Library/LaunchAgents/\(DaemonIdentity.plistName)")
        let data = try Data(contentsOf: url)
        return try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
    }

    @Test func theServiceIsNamedAfterTheLabel() {
        #expect(DaemonIdentity.personServiceName == "\(DaemonIdentity.label).person")
    }

    @Test func theAgentDeclaresTheRendezvousMachService() throws {
        let plist = try Self.plist()
        #expect(plist["Label"] as? String == DaemonIdentity.label)
        let services = try #require(plist["MachServices"] as? [String: Any])
        #expect(services.keys.sorted() == [DaemonIdentity.personServiceName])
        #expect(services[DaemonIdentity.personServiceName] as? Bool == true)
    }

    // `--person-service <name>` in ProgramArguments: `IsolationTests.theDaemonIsStartedWithItsMenuBarHelper`.

    /// No daemon answers: nil, promptly, never a hang until the timeout (each connect waits on it).
    @Test func aServiceNobodyServesGivesNoTicket() async {
        let started = ContinuousClock.now
        let nonce = String(repeating: "ab", count: PersonTicket.hexLength / 2)
        let ticket = await PersonTicketFetcher.fetch(
            nonce: nonce, service: "com.butitworks.percolator.tests.none-\(UUID().uuidString)", timeout: TestTiming.beyondTheTimeLimit
        )
        #expect(ticket == nil)
        #expect(ContinuousClock.now - started < TestTiming.prompt)
    }

    /// A malformed nonce (#515) gets no ticket.
    @Test func aMalformedNonceGivesNoTicket() async {
        let ticket = await PersonTicketFetcher.fetch(nonce: "nope", service: "com.butitworks.percolator.tests.none", timeout: .seconds(10))
        #expect(ticket == nil)
    }
}
