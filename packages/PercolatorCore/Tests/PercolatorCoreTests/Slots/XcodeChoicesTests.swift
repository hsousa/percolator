import Foundation
import PercolatorProtocol
import Slots
import SlotsClient
import Synchronization
import Testing
@testable import PercolatorCore

/// A listing whose answer the test sets, counting its calls.
final class FakeXcodeListing: XcodeListing {
    struct Down: Error, CustomStringConvertible { var description: String { "xcslot: boom" } }

    private let state = Mutex<(xcodes: [InstalledXcode]?, calls: Int)>((nil, 0))

    init(_ xcodes: [InstalledXcode]?) { state.withLock { $0.xcodes = xcodes } }

    func set(_ xcodes: [InstalledXcode]?) { state.withLock { $0.xcodes = xcodes } }
    var calls: Int { state.withLock { $0.calls } }

    func xcodes() async throws -> [InstalledXcode] {
        let xcodes = state.withLock { state in
            state.calls += 1
            return state.xcodes
        }
        guard let xcodes else { throw Down() }
        return xcodes
    }

    static let installed = [
        InstalledXcode(path: "/Applications/Xcode-27.3-beta-1.app", version: "27.3", build: "27D5001a", beta: true, betaNumber: 1),
        InstalledXcode(path: "/Applications/Xcode.app", version: "27.2", build: "27C5050", selected: true),
        InstalledXcode(path: "/Applications/Xcode-27.1.app", version: "27.1", build: "27B52"),
    ]
}

/// Collects the warnings `XcodeChoices` posts.
final class NoticeLog: Sendable {
    private let notices = Mutex<[(AgentID, String)]>([])
    var all: [(AgentID, String)] { notices.withLock { $0 } }
    var texts: [String] { all.map(\.1) }
    func append(_ agent: AgentID, _ text: String) { notices.withLock { $0.append((agent, text)) } }
}

@Suite(.timeLimit(.minutes(1))) struct XcodeChoicesTests {
    static let host = HostID(rawValue: "local")
    static let core = AgentID(host: host, local: "core")
    static let other = AgentID(host: host, local: "other")

    static func project(_ xcode: String? = nil) -> Project {
        Project(id: ProjectID(host: host, local: "p"), name: "p", path: "/nowhere/app", isGitRepository: false, xcode: xcode)
    }

    static func session(_ xcode: String? = nil, agents: [AgentID] = [core]) -> Session {
        Session(
            id: SessionID(host: host, local: "s"), projectID: project().id, name: "s", workspace: .root, status: .idle,
            agents: agents.map { Agent(id: $0, conversationID: nil, previousConversationIDs: []) }, createdAt: Date(), lastActivityAt: Date(), xcode: xcode)
    }

    private static func choices(_ listing: (any XcodeListing)?, log: NoticeLog, clock: ManualClock = ManualClock()) async -> XcodeChoices {
        let choices = XcodeChoices(listing: listing, clock: clock)
        await choices.setWarn { log.append($0, $1) }
        return choices
    }

    @Test(arguments: [
        // (session, project, expected DEVELOPER_DIR)
        (String?.none, String?.none, String?.none),
        (nil, "27.1", "/Applications/Xcode-27.1.app/Contents/Developer"),
        ("27C5050", "27.1", "/Applications/Xcode.app/Contents/Developer"),
        ("27.3 beta", nil, "/Applications/Xcode-27.3-beta-1.app/Contents/Developer"),
        // A major alone is its newest release, never a beta.
        ("27", nil, "/Applications/Xcode.app/Contents/Developer"),
    ])
    func theSessionsChoiceWinsOverTheProjects(session: String?, project: String?, expected: String?) async {
        let log = NoticeLog()
        let choices = await Self.choices(FakeXcodeListing(FakeXcodeListing.installed), log: log)
        let environment = await choices.adding(
            to: ["PATH": "/bin"], session: Self.session(session), project: Self.project(project), notify: nil)
        #expect(environment["DEVELOPER_DIR"] == expected)
        #expect(environment["PATH"] == "/bin")
        #expect(log.all.isEmpty)
    }

    @Test func noChoiceNeverAsksXcslotAndKeepsAnInheritedDeveloperDir() async {
        let listing = FakeXcodeListing(FakeXcodeListing.installed)
        let choices = await Self.choices(listing, log: NoticeLog())
        let base = ["DEVELOPER_DIR": "/Inherited.app/Contents/Developer"]
        #expect(await choices.adding(to: base, session: Self.session(), project: Self.project(), notify: nil) == base)
        #expect(listing.calls == 0)
    }

    @Test func aResolvedChoiceReplacesAnInheritedDeveloperDir() async {
        let choices = await Self.choices(FakeXcodeListing(FakeXcodeListing.installed), log: NoticeLog())
        let environment = await choices.adding(
            to: ["DEVELOPER_DIR": "/Inherited.app/Contents/Developer"], session: Self.session(), project: Self.project("27.1"), notify: nil)
        #expect(environment["DEVELOPER_DIR"] == "/Applications/Xcode-27.1.app/Contents/Developer")
    }

    @Test func aMissingXcodeLeavesTheBaseAndWarnsTheLaunchingAgentOnce() async {
        let log = NoticeLog()
        let listing = FakeXcodeListing(FakeXcodeListing.installed)
        let clock = ManualClock()
        let choices = await Self.choices(listing, log: log, clock: clock)
        let base = ["DEVELOPER_DIR": "/Inherited.app/Contents/Developer"]
        let session = Self.session("26.4", agents: [Self.core, Self.other])
        #expect(await choices.adding(to: base, session: session, project: Self.project("27.1"), notify: Self.other) == base)
        clock.advance(by: XcodeChoices.listingLifetime)
        #expect(await choices.adding(to: base, session: session, project: Self.project("27.1"), notify: Self.other) == base)
        #expect(log.all.map(\.0) == [Self.other])
        #expect(log.texts == ["Xcode 26.4 (this session's choice) isn't installed: new agents and terminals use the default Xcode."])
        // Looked up again once the last listing is older than `listingLifetime`.
        #expect(listing.calls == 2)
    }

    @Test func aTerminalLaunchWarnsTheSessionsFirstAgentAndASessionWithoutOneIsOnlyLogged() async {
        let log = NoticeLog()
        let choices = await Self.choices(FakeXcodeListing([]), log: log)
        _ = await choices.adding(to: [:], session: Self.session(agents: [Self.core, Self.other]), project: Self.project("27"), notify: nil)
        #expect(log.all.map(\.0) == [Self.core])
        #expect(log.texts.first?.contains("the project's choice") == true)

        let quiet = NoticeLog()
        let lonely = await Self.choices(FakeXcodeListing([]), log: quiet)
        #expect(await lonely.adding(to: [:], session: Self.session(agents: []), project: Self.project("27"), notify: nil) == [:])
        #expect(quiet.all.isEmpty)
        // Nobody was told, so the next launch that can tell someone does.
        _ = await lonely.adding(to: [:], session: Self.session(), project: Self.project("27"), notify: nil)
        #expect(quiet.all.map(\.0) == [Self.core])
    }

    @Test func aWarningBeforeTheHandlerIsSetIsPostedByTheNextLaunch() async {
        let log = NoticeLog()
        let choices = XcodeChoices(listing: FakeXcodeListing([]), clock: ManualClock())
        _ = await choices.adding(to: [:], session: Self.session("27.2"), project: Self.project(), notify: nil)
        await choices.setWarn { log.append($0, $1) }
        _ = await choices.adding(to: [:], session: Self.session("27.2"), project: Self.project(), notify: nil)
        #expect(log.all.count == 1)
    }

    @Test func aChangedChoiceThatIsMissingWarnsAgainEvenWhenItWasWarnedBefore() async {
        let log = NoticeLog()
        let choices = await Self.choices(FakeXcodeListing(FakeXcodeListing.installed), log: log)
        for value in ["26.4", "26.5", "27.2", "26.4"] {
            _ = await choices.adding(to: [:], session: Self.session(value), project: Self.project(), notify: nil)
        }
        #expect(log.texts.map { $0.prefix(10) } == ["Xcode 26.4", "Xcode 26.5", "Xcode 26.4"])
    }

    @Test func aStoredValueThatIsNoVersionIsSaidSoWithoutAskingXcslot() async {
        let log = NoticeLog()
        let listing = FakeXcodeListing(FakeXcodeListing.installed)
        let choices = await Self.choices(listing, log: log)
        #expect(await choices.adding(to: ["A": "1"], session: Self.session(), project: Self.project("Xcode 27"), notify: nil) == ["A": "1"])
        #expect(log.texts == ["Xcode Xcode 27 (the project's choice) isn't an Xcode version or build: new agents and terminals use the default Xcode."])
        #expect(listing.calls == 0)
    }

    @Test func launchesWithinTheLifetimeShareOneListingAndTheListIsFresh() async throws {
        let listing = FakeXcodeListing(FakeXcodeListing.installed)
        let clock = ManualClock()
        let choices = await Self.choices(listing, log: NoticeLog(), clock: clock)
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<6 {
                group.addTask { _ = await choices.adding(to: [:], session: Self.session("27.2"), project: Self.project(), notify: nil) }
            }
        }
        #expect(listing.calls == 1)
        // A picker's list asks xcslot now, and its answer serves the next launches.
        _ = try await choices.list()
        #expect(listing.calls == 2)
        _ = await choices.adding(to: [:], session: Self.session("27.2"), project: Self.project(), notify: nil)
        #expect(listing.calls == 2)
        clock.advance(by: XcodeChoices.listingLifetime)
        _ = await choices.adding(to: [:], session: Self.session("27.2"), project: Self.project(), notify: nil)
        #expect(listing.calls == 3)
    }

    @Test func aFailedListingIsKeptForTheLifetimeToo() async {
        let listing = FakeXcodeListing(nil)
        let choices = await Self.choices(listing, log: NoticeLog())
        _ = await choices.adding(to: [:], session: Self.session("27.2"), project: Self.project(), notify: nil)
        _ = await choices.adding(to: [:], session: Self.session("27.2"), project: Self.project(), notify: nil)
        #expect(listing.calls == 1)
    }

    @Test func anXcslotFailureOrNoXcslotIsAWarningNotAFailure() async {
        let log = NoticeLog()
        let failing = await Self.choices(FakeXcodeListing(nil), log: log)
        #expect(await failing.adding(to: ["A": "1"], session: Self.session("27.2"), project: Self.project(), notify: nil) == ["A": "1"])
        let none = await Self.choices(nil, log: log)
        #expect(await none.adding(to: ["A": "1"], session: Self.session("27.2"), project: Self.project(), notify: nil) == ["A": "1"])
        #expect(log.texts == [
            "Xcode 27.2 (this session's choice) couldn't be looked up (xcslot: boom): new agents and terminals use the default Xcode.",
            "Xcode 27.2 (this session's choice) couldn't be looked up (no xcslot): new agents and terminals use the default Xcode.",
        ])
    }

    @Test func aChoiceThatResolvesAgainWarnsAgainWhenItGoesMissing() async {
        let log = NoticeLog()
        let listing = FakeXcodeListing([])
        let clock = ManualClock()
        let choices = await Self.choices(listing, log: log, clock: clock)
        let session = Self.session("27.2")
        _ = await choices.adding(to: [:], session: session, project: Self.project(), notify: nil)
        listing.set(FakeXcodeListing.installed)
        clock.advance(by: XcodeChoices.listingLifetime)
        #expect(await choices.adding(to: [:], session: session, project: Self.project(), notify: nil)["DEVELOPER_DIR"] != nil)
        listing.set([])
        clock.advance(by: XcodeChoices.listingLifetime)
        _ = await choices.adding(to: [:], session: session, project: Self.project(), notify: nil)
        #expect(log.all.count == 2)
    }

    @Test func aStoredChoiceIsAVersionOrBuild() throws {
        #expect(try XcodeChoices.validated(nil) == nil)
        #expect(try XcodeChoices.validated("  ") == nil)
        #expect(try XcodeChoices.validated(" 27.2 ") == "27.2")
        #expect(try XcodeChoices.validated("27.2\n") == "27.2")
        #expect(try XcodeChoices.validated("27C5050") == "27C5050")
        #expect(try XcodeChoices.validated("27") == "27")
        #expect(try XcodeChoices.validated("27.3 beta 2") == "27.3 beta 2")
        for bad in ["/Applications/Xcode.app", "latest", "27.2\n27.1", "# 27", String(repeating: "1", count: 65)] {
            #expect(throws: ProtocolError.self) { try XcodeChoices.validated(bad) }
        }
    }

    @Test func theListIsXcslotsAndAFailureIsAnInternalError() async throws {
        let choices = XcodeChoices(listing: FakeXcodeListing(FakeXcodeListing.installed), clock: ManualClock())
        let list = try await choices.list()
        #expect(list.xcodes.map(\.build) == ["27D5001a", "27C5050", "27B52"])
        #expect(list.xcodes[0] == XcodeInstall(
            path: "/Applications/Xcode-27.3-beta-1.app", version: "27.3", build: "27D5001a", beta: true, betaNumber: 1))
        #expect(list.xcodes[1].selected)
        for failing in [XcodeChoices(listing: FakeXcodeListing(nil), clock: ManualClock()), XcodeChoices(listing: nil, clock: ManualClock())] {
            await #expect { try await failing.list() } throws: { ($0 as? ProtocolError)?.code == .internalError }
        }
    }
}

/// The bundled `xcslot`'s answer read through a runner (no real `xcslot`).
@Suite(.timeLimit(.minutes(1))) struct XcslotXcodesTests {
    struct Runner: CommandRunning {
        var result: CommandResult
        func run(
            _ executable: URL, arguments: [String], currentDirectory: URL?, environment: [String: String]?, timeout: Duration?
        ) async throws -> CommandResult {
            #expect(arguments == ["xcode", "list", "--json", "--api", "1"])
            #expect(environment == ["XCSLOT_HOME": "/h"])
            #expect(timeout == XcslotXcodes.timeout)
            return result
        }
    }

    private func listing(_ result: CommandResult) -> XcslotXcodes {
        XcslotXcodes(binary: URL(fileURLWithPath: "/x/xcslot"), environment: { ["XCSLOT_HOME": "/h"] }, runner: Runner(result: result))
    }

    @Test func itDecodesTheListAndFailsOnAnExitOrGarbage() async throws {
        let json = #"{"api":1,"kind":"xcodes","xcodes":[{"path":"/A.app","version":"27.2","build":"27C5050","selected":true}]}"#
        let xcodes = try await listing(CommandResult(status: 0, stdout: json, stderr: "")).xcodes()
        #expect(xcodes.map(\.developerDir) == ["/A.app/Contents/Developer"])
        await #expect { try await listing(CommandResult(status: 64, stdout: "", stderr: "xcslot: usage\n")).xcodes() } throws: {
            "\($0)" == "xcslot: usage"
        }
        for garbage in ["nope", #"{"api":2,"kind":"xcodes","xcodes":[]}"#, #"{"api":1,"kind":"status","pools":[]}"#] {
            await #expect(throws: (any Error).self) { try await listing(CommandResult(status: 0, stdout: garbage, stderr: "")).xcodes() }
        }
    }
}
