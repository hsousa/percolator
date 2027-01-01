import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing

@Suite(.timeLimit(.minutes(1))) struct AppURLRouteTests {
    static let here = HostID(rawValue: "mac")
    static let session = SessionID(host: here, local: "3f2c-11")

    @Test func aSessionURLRoundTrips() {
        let url = AppURLRoute.sessionURL(Self.session, scheme: "percolator-dev")
        #expect(url.absoluteString == "percolator-dev://session?id=mac:3f2c-11")
        #expect(AppURLRoute.parse(url, localHost: Self.here, scheme: "percolator-dev") == .session(Self.session))
    }

    @Test func aRealSessionIDRoundTrips() {
        let id = SessionID(host: Self.here)
        let url = AppURLRoute.sessionURL(id, scheme: PairingLink.releaseScheme)
        #expect(AppURLRoute.parse(url, localHost: Self.here, scheme: PairingLink.releaseScheme) == .session(id))
    }

    @Test func beforeTheDaemonAnswersAnyHostIsTaken() {
        let url = AppURLRoute.sessionURL(Self.session, scheme: "percolator-dev")
        #expect(AppURLRoute.parse(url, localHost: nil, scheme: "percolator-dev") == .session(Self.session))
    }

    /// #1709: whichever known host has it (`HostsStore.target(of:isSettled:)`); a simulator tab stays This Mac's.
    @Test func anotherHostsSessionIsTakenButNotItsSimulator() {
        let other = SessionID(host: HostID(rawValue: "studio"), local: "x")
        #expect(AppURLRoute.parse(AppURLRoute.sessionURL(other, scheme: "percolator-dev"), localHost: Self.here, scheme: "percolator-dev") == .session(other))
        let simulator = AppURLRoute.simulatorURL(other, udid: AppURLRouteQueueSimulatorTests.udid, scheme: "percolator-dev")
        #expect(AppURLRoute.parse(simulator, localHost: Self.here, scheme: "percolator-dev") == .ignored)
    }

    @Test func theHostAndSchemeAreCaseInsensitive() throws {
        let url = try #require(URL(string: "Percolator-Dev://SESSION?id=mac:3f2c-11"))
        #expect(AppURLRoute.parse(url, localHost: Self.here, scheme: "percolator-dev") == .session(Self.session))
    }

    @Test(arguments: [
        "percolator-dev://session", "percolator-dev://session?id=", "percolator-dev://session?id=nocolon",
        "percolator-dev://session?id=:x", "percolator-dev://session?id=mac:", "percolator-dev://session?sid=mac:x",
        "percolator-dev://session?id=mac:x&id=mac:y", "percolator://session?id=mac:x",
        "percolator-dev://session?id", "http://session?id=mac:x",
    ])
    func aMalformedSessionLinkIsIgnored(text: String) throws {
        #expect(AppURLRoute.parse(try #require(URL(string: text)), localHost: Self.here, scheme: "percolator-dev") == .ignored)
    }

    @Test(arguments: [
        "percolator-dev://session?id=mac:a%0Ab", "percolator-dev://session?id=mac:a%20b",
        "percolator-dev://session?id=mac:a%E2%80%AEb", "percolator-dev://session?id=mac:a%00b",
    ])
    func aHostileSessionIDIsIgnored(text: String) throws {
        #expect(AppURLRoute.parse(try #require(URL(string: text)), localHost: Self.here, scheme: "percolator-dev") == .ignored)
    }

    @Test func anOverlongSessionIDIsIgnored() throws {
        let longest = String(repeating: "a", count: AppURLRoute.maxIDLength - 4)
        let fits = try #require(URL(string: "percolator-dev://session?id=mac:\(longest)"))
        #expect(
            AppURLRoute.parse(fits, localHost: Self.here, scheme: "percolator-dev")
                == .session(SessionID(host: Self.here, local: longest))
        )
        let tooLong = try #require(URL(string: "percolator-dev://session?id=mac:\(longest)a"))
        #expect(AppURLRoute.parse(tooLong, localHost: Self.here, scheme: "percolator-dev") == .ignored)
        let huge = try #require(URL(string: "percolator-dev://session?id=mac:" + String(repeating: "x", count: 100_000)))
        #expect(AppURLRoute.parse(huge, localHost: Self.here, scheme: "percolator-dev") == .ignored)
    }

    @Test(arguments: ["percolator-dev://pair?v=1&k=x", "percolator://pair?v=1", "percolator-dev://other"])
    func everythingElseGoesToAddHostAsBefore(text: String) throws {
        let url = try #require(URL(string: text))
        #expect(AppURLRoute.parse(url, localHost: Self.here, scheme: "percolator-dev") == .addHost(text))
    }
}

@Suite(.timeLimit(.minutes(1))) struct AppURLRouteSlotJobTests {
    @Test(arguments: ["xcode:7", "vm:0", "my-pool_2:18446744073709551615"])
    func aJobURLRoundTrips(_ job: String) {
        let url = AppURLRoute.slotJobURL(job, scheme: "percolator-dev")
        #expect(url.absoluteString == "percolator-dev://slot-job?id=\(job)")
        #expect(AppURLRoute.parse(url, localHost: AppURLRouteTests.here, scheme: "percolator-dev") == .slotJob(job))
        #expect(AppURLRoute.parse(url, localHost: nil, scheme: "percolator-dev") == .slotJob(job))
    }

    @Test(arguments: [
        "percolator-dev://slot-job?id=", "percolator-dev://slot-job?id=xcode", "percolator-dev://slot-job?id=xcode:",
        "percolator-dev://slot-job?id=:7", "percolator-dev://slot-job?id=xcode:7a", "percolator-dev://slot-job?id=xcode:-7",
        "percolator-dev://slot-job?id=x/y:7", "percolator-dev://slot-job?id=x%20y:7", "percolator-dev://slot-job?id=xcode:7:8",
        "percolator-dev://slot-job?id=xcode:99999999999999999999", "percolator-dev://slot-job",
        "percolator-dev://slot-job?id=xcode:7&id=vm:1", "percolator-dev://slot-job?job=xcode:7", "percolator://slot-job?id=xcode:7",
        "percolator-dev://slot-job?id=\(String(repeating: "a", count: 300)):1",
    ])
    func aMalformedJobLinkIsIgnored(_ text: String) throws {
        let url = try #require(URL(string: text))
        #expect(AppURLRoute.parse(url, localHost: AppURLRouteTests.here, scheme: "percolator-dev") == .ignored)
    }

    @Test func theHostIsCaseInsensitiveLikeSessions() throws {
        let url = try #require(URL(string: "Percolator-Dev://Slot-Job?id=xcode:7"))
        #expect(AppURLRoute.parse(url, localHost: nil, scheme: "percolator-dev") == .slotJob("xcode:7"))
    }
}

@Suite(.timeLimit(.minutes(1))) struct AppURLRouteQueueSimulatorTests {
    static let udid = "BD72CB23-519C-4469-9C00-9EC5647689FC"

    @Test func aQueueSimulatorURLRoundTrips() {
        let url = AppURLRoute.queueSimulatorURL(Self.udid, scheme: "percolator-dev")
        #expect(url.absoluteString == "percolator-dev://build-queue?simulator=\(Self.udid)")
        #expect(AppURLRoute.parse(url, localHost: nil, scheme: "percolator-dev") == .queueSimulator(Self.udid))
    }

    @Test(arguments: [
        "percolator-dev://build-queue", "percolator-dev://build-queue?simulator=", "percolator-dev://build-queue?simulator=booted",
        "percolator-dev://build-queue?udid=\(udid)", "percolator-dev://build-queue?simulator=\(udid)&simulator=\(udid)",
        "percolator://build-queue?simulator=\(udid)",
    ])
    func aMalformedOneIsIgnored(text: String) throws {
        #expect(AppURLRoute.parse(try #require(URL(string: text)), localHost: nil, scheme: "percolator-dev") == .ignored)
    }
}

@Suite(.timeLimit(.minutes(1))) struct AppURLRouteIssueTests {
    @Test func anIssueURLRoundTrips() throws {
        let item = try #require(WorkItemRecognizer.item(for: "https://github.com/Acme/widgets/issues/42#issuecomment-1"))
        let url = AppURLRoute.issueURL(item, scheme: "percolator-dev")
        #expect(url.absoluteString == "percolator-dev://issue?url=https://github.com/Acme/widgets/issues/42")
        #expect(AppURLRoute.parse(url, localHost: nil, scheme: "percolator-dev") == .issue(item))
    }

    @Test(arguments: [
        "percolator-dev://issue", "percolator-dev://issue?url=", "percolator-dev://issue?url=https://github.com/a/b/pull/1",
        "percolator-dev://issue?url=https://evil.example/a/b/issues/1", "percolator-dev://issue?url=https://github.com@evil.example/a/b/issues/1",
        "percolator-dev://issue?url=https://github.com/a/b/issues/1&prompt=rm", "percolator-dev://issue?address=https://github.com/a/b/issues/1",
        "percolator-dev://issue?url=https://gitlab.com/a/b/-/issues/1", "percolator://issue?url=https://github.com/a/b/issues/1",
        "percolator-dev://issue?url=https://github.com/a/b/issues/1%0A2",
    ])
    func anyOtherIsIgnored(text: String) throws {
        #expect(AppURLRoute.parse(try #require(URL(string: text)), localHost: nil, scheme: "percolator-dev") == .ignored)
    }
}
