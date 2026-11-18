import CryptoKit
import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// The loopback finish (#161): the CLI hands the link whose redirect is its own listener to `$BROWSER`; a local
/// requester gets that link (no code to paste), a remote one the printed link.
@Suite(.timeLimit(.minutes(1))) struct AccountLoginLoopbackTests {
    /// A link the CLI hands to `$BROWSER` whose redirect leaves the machine.
    static let foreignRedirect = "https://claude.ai/oauth/authorize?code=true&redirect_uri=https%3A%2F%2Fevil.example%2Fcallback&state=s1"

    @Test(arguments: [
        FakeLine.loginLoopbackURL,
        "https://claude.ai/oauth/authorize?redirect_uri=http%3A%2F%2F127.0.0.1%3A8123%2Fcallback&state=s1",
        "https://claude.ai/oauth/authorize?redirect_uri=http://localhost:1/callback",
        // URL hosts are case-insensitive.
        "https://claude.ai/oauth/authorize?redirect_uri=http%3A%2F%2FLOCALHOST%3A1%2Fcallback",
    ])
    func aLoopbackLinkRedirectsToThisMachineOverHTTP(_ link: String) {
        #expect(AccountLoginService.isLoopbackLink(link))
    }

    @Test(arguments: [
        foreignRedirect,
        FakeLine.loginURL,
        // The page itself must be https.
        "http://claude.ai/oauth/authorize?redirect_uri=http%3A%2F%2Flocalhost%3A54545%2Fcallback",
        // The listener speaks plain http on loopback; anything else isn't the CLI's.
        "https://claude.ai/oauth/authorize?redirect_uri=https%3A%2F%2Flocalhost%3A54545%2Fcallback",
        "https://claude.ai/oauth/authorize?redirect_uri=http%3A%2F%2Flocalhost.evil.example%2Fcallback",
        "https://claude.ai/oauth/authorize?redirect_uri=http%3A%2F%2Fevil.example%2F%3Fx%3Dlocalhost",
        // `localhost` as userinfo: the host is evil.example.
        "https://claude.ai/oauth/authorize?redirect_uri=http%3A%2F%2Flocalhost%40evil.example%2Fcallback",
        // Userinfo on a loopback host is never the CLI's.
        "https://claude.ai/oauth/authorize?redirect_uri=http%3A%2F%2Fuser%40localhost%3A1%2Fcallback",
        // IPv6 loopback: the CLI never sends it; such a login falls back to the printed link after the grace.
        "https://claude.ai/oauth/authorize?redirect_uri=http%3A%2F%2F%5B%3A%3A1%5D%3A1%2Fcallback",
        "not a link",
        "",
    ])
    func anythingElseIsNotALoopbackLink(_ link: String) {
        #expect(!AccountLoginService.isLoopbackLink(link))
    }

    @Test(.timeLimit(.minutes(1)))
    func aLocalLoginGetsTheLinkTheCLIHandsToBrowserAndNeverAsksForACode() async throws {
        let f = try await LoginFixture.make()
        defer { f.temp.remove() }
        let work = try await f.accounts.create(label: "Work")
        try f.fake.enqueue(["#browser \(FakeLine.loginLoopbackURL)"] + FakeLine.loginOpening + [
            "#partial Paste code here if prompted > ", "#waitfile done", "#exit 0",
        ])
        let logins = f.service()
        let reports = LoginReports()

        #expect(try await logins.start(work.id, reports: reports) == FakeLine.loginLoopbackURL)
        // The CLI's paste prompt was read, and still nothing asks for a code.
        #expect(await TerminalProbe.eventually { await logins.promptCount(work.id) == 1 })
        try await Task.sleep(for: .milliseconds(200))
        #expect(reports.all.isEmpty)
        try f.fake.touch("done")
        #expect(await reports.wait(for: 1) == [.ended(.succeeded)])
        #expect(await TerminalProbe.eventually { f.scratchEntries.isEmpty })
    }

    @Test(.timeLimit(.minutes(1)))
    func theLinkHandedToBrowserAfterThePrintedOneStillWinsWithinTheGrace() async throws {
        let f = try await LoginFixture.make()
        defer { f.temp.remove() }
        let work = try await f.accounts.create(label: "Work")
        try f.fake.enqueue(FakeLine.loginOpening + ["#sleep 0.5", "#browser \(FakeLine.loginLoopbackURL)", "#waitfile done", "#exit 0"])
        let logins = f.service(loopbackGrace: .seconds(10))
        #expect(try await logins.start(work.id, reports: LoginReports()) == FakeLine.loginLoopbackURL)
        _ = await logins.cancel(work.id)
    }

    @Test(.timeLimit(.minutes(1)))
    func aCLIThatNeverCallsBrowserFallsBackToThePrintedLinkAndThePastedCode() async throws {
        let f = try await LoginFixture.make()
        defer { f.temp.remove() }
        let work = try await f.accounts.create(label: "Work")
        try f.fake.enqueue(FakeLine.loginOpening + ["#partial Paste code here if prompted > ", "#touch printed", "#await", "#exit 0"])
        // The grace and the polls run on the manual clock (#775): the printed link comes out only once the grace has
        // passed on it, however long the machine took.
        let clock = ManualClock()
        let grace: Duration = .seconds(10)
        let poll: Duration = .milliseconds(100)
        let logins = f.service(loopbackGrace: grace, pollInterval: poll, clock: clock)
        let reports = LoginReports()

        let start = Task { try await logins.start(work.id, reports: reports) }
        // The link is out before the clock moves: polls that saw no link yet would move the clock past the grace
        // without any grace waited, and the check below would pass on a login that never waited it.
        #expect(await f.fake.reached("printed"))
        // One poll per sleeper from here to the end of the test (the watch after the link polls on the clock too).
        let advancing = Task {
            while !Task.isCancelled {
                await clock.waitForSleepers(1)
                clock.advance(by: poll)
            }
        }
        defer { advancing.cancel() }
        #expect(try await untilCancelled(start) == FakeLine.loginURL)
        // It waited the grace for a loopback link first.
        #expect(clock.now.offset >= grace)
        #expect(await reports.wait(for: 1) == [.needsCode])
        try await logins.submitCode(work.id, code: "abc")
        #expect(try await f.fake.waitForStdin(count: 1) == ["abc"])
        #expect(await reports.wait(for: 2) == [.needsCode, .ended(.succeeded)])
    }

    @Test(.timeLimit(.minutes(1)))
    func aRemoteLoginGetsThePrintedLinkAtOnceEvenWhenTheCLICallsBrowser() async throws {
        let f = try await LoginFixture.make()
        defer { f.temp.remove() }
        let work = try await f.accounts.create(label: "Work")
        try f.fake.enqueue(["#browser \(FakeLine.loginLoopbackURL)"] + FakeLine.loginOpening + [
            "#partial Paste code here if prompted > ", "#await", "#exit 0",
        ])
        // A grace this long would show if a remote login waited it.
        let logins = f.service(loopbackGrace: .seconds(30))
        let reports = LoginReports()

        #expect(try await logins.start(work.id, loopback: false, reports: reports) == FakeLine.loginURL)
        #expect(await reports.wait(for: 1) == [.needsCode])
        // The CLI still ran the capture, not a browser of its own.
        #expect(f.fake.launchBrowsers().first?.isEmpty == false)
        try await logins.submitCode(work.id, code: "abc")
        #expect(await reports.wait(for: 2) == [.needsCode, .ended(.succeeded)])
    }

    @Test(.timeLimit(.minutes(1)))
    func aLinkHandedToBrowserThatRedirectsElsewhereIsIgnored() async throws {
        let f = try await LoginFixture.make()
        defer { f.temp.remove() }
        let work = try await f.accounts.create(label: "Work")
        try f.fake.enqueue(["#browser \(Self.foreignRedirect)"] + FakeLine.loginOpening + ["#waitfile done", "#exit 0"])
        let logins = f.service()
        #expect(try await logins.start(work.id, reports: LoginReports()) == FakeLine.loginURL)
        _ = await logins.cancel(work.id)
    }

    @Test(.timeLimit(.minutes(1)))
    func aLoopbackLinkFromACLIThatExitedIsNeverHandedOut() async throws {
        let f = try await LoginFixture.make()
        defer { f.temp.remove() }
        let work = try await f.accounts.create(label: "Work")
        try f.fake.enqueue(["#waitfile go", "#browser \(FakeLine.loginLoopbackURL)", "#stderr Error: listener failed", "#exit 1"])
        // The polls sleep on the manual clock: the first sees nothing (the fake waits on `go`), the next runs only once
        // the CLI recorded its link and is gone. A real 1 s interval let a poll land between the two under load (#670).
        let clock = ManualClock()
        let logins = f.service(clock: clock)
        let reports = LoginReports()
        let start = Task { try await logins.start(work.id, reports: reports) }
        await clock.waitForSleepers(1)
        #expect(await waitFor { !f.fake.launchPIDs().isEmpty })
        let pid = try #require(f.fake.launchPIDs().first)
        try f.fake.touch("go")
        #expect(await waitFor { kill(pid, 0) != 0 }, "the fake exited and was reaped")
        clock.advance(by: .milliseconds(20))
        await expectAccountError(.launchFailed) { _ = try await untilCancelled(start) }
        #expect(f.fake.launchBrowsers().first?.isEmpty == false)
        #expect(reports.all.isEmpty)
        #expect(await !logins.isRunning(work.id))
        #expect(await TerminalProbe.eventually { f.scratchEntries.isEmpty })
    }

    // MARK: Ending a login during the grace

    /// Starts a loopback login whose CLI printed its link and never calls `BROWSER`, and returns once the printed link is
    /// out (the paste prompt after it was read): the start is then waiting out its grace.
    private func startInGrace(
        _ f: LoginFixture, _ logins: AccountLoginService, _ account: AccountID, owner: UUID? = nil
    ) async throws -> Task<String, any Error> {
        try f.fake.enqueue(FakeLine.loginOpening + ["#partial Paste code here if prompted > ", "#waitfile done", "#exit 0"])
        let task = Task { try await logins.start(account, owner: owner, reports: LoginReports()) }
        #expect(await TerminalProbe.eventually { await logins.promptCount(account) == 1 })
        return task
    }

    private func expectInterrupted(
        _ task: Task<String, any Error>, _ end: AccountLoginService.End, sourceLocation: SourceLocation = #_sourceLocation
    ) async {
        do {
            _ = try await task.value
            Issue.record("expected an interruption", sourceLocation: sourceLocation)
        } catch let error as AccountLoginService.Interrupted {
            #expect(error.end == end, sourceLocation: sourceLocation)
        } catch {
            Issue.record("unexpected error \(error)", sourceLocation: sourceLocation)
        }
    }

    /// Nothing of the login is left: no process, no capture, not running.
    private func expectNothingLeft(
        _ f: LoginFixture, _ logins: AccountLoginService, _ account: AccountID, sourceLocation: SourceLocation = #_sourceLocation
    ) async {
        #expect(await TerminalProbe.eventually { f.registry.live.isEmpty }, sourceLocation: sourceLocation)
        #expect(await TerminalProbe.eventually { f.scratchEntries.isEmpty }, sourceLocation: sourceLocation)
        #expect(await !logins.isRunning(account), sourceLocation: sourceLocation)
    }

    @Test(.timeLimit(.minutes(1)))
    func cancellingDuringTheGraceInterruptsTheStart() async throws {
        let f = try await LoginFixture.make()
        defer { f.temp.remove() }
        let work = try await f.accounts.create(label: "Work")
        let logins = f.service(loopbackGrace: .seconds(10))
        let waiting = try await startInGrace(f, logins, work.id)

        #expect(await logins.cancel(work.id))
        await expectInterrupted(waiting, .cancelled)
        await expectNothingLeft(f, logins, work.id)
    }

    @Test(.timeLimit(.minutes(1)))
    func itsConnectionEndingDuringTheGraceInterruptsTheStart() async throws {
        let f = try await LoginFixture.make()
        defer { f.temp.remove() }
        let work = try await f.accounts.create(label: "Work")
        let logins = f.service(loopbackGrace: .seconds(10))
        let connection = UUID()
        let waiting = try await startInGrace(f, logins, work.id, owner: connection)

        await logins.connectionEnded(connection)
        await expectInterrupted(waiting, .connectionLost)
        await expectNothingLeft(f, logins, work.id)
    }

    @Test(.timeLimit(.minutes(1)))
    func cancellingTheRequestDuringTheGraceInterruptsTheStart() async throws {
        let f = try await LoginFixture.make()
        defer { f.temp.remove() }
        let work = try await f.accounts.create(label: "Work")
        let logins = f.service(loopbackGrace: .seconds(10))
        let waiting = try await startInGrace(f, logins, work.id)

        waiting.cancel()
        await expectInterrupted(waiting, .connectionLost)
        await expectNothingLeft(f, logins, work.id)
    }

    // MARK: The capture directory

    /// The running login's `BROWSER`, checked: an executable in a private dir of its own under the scratch directory.
    private func checkedCapture(_ f: LoginFixture, sourceLocation: SourceLocation = #_sourceLocation) throws -> URL {
        let browser = try #require(f.fake.launchBrowsers().last, sourceLocation: sourceLocation)
        let script = URL(fileURLWithPath: browser)
        let directory = script.deletingLastPathComponent()
        #expect(directory.deletingLastPathComponent().standardizedFileURL.path == LoginFixture.scratch(in: f.temp).standardizedFileURL.path, sourceLocation: sourceLocation)
        #expect(directory.lastPathComponent.hasPrefix("percolator-login-"), sourceLocation: sourceLocation)
        #expect(FileManager.default.isExecutableFile(atPath: script.path), sourceLocation: sourceLocation)
        let attributes = try FileManager.default.attributesOfItem(atPath: directory.path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o700, sourceLocation: sourceLocation)
        return directory
    }

    private func gone(_ directory: URL) async -> Bool {
        await TerminalProbe.eventually { !FileManager.default.fileExists(atPath: directory.path) }
    }

    @Test(.timeLimit(.minutes(1)))
    func browserIsAPrivateCaptureRemovedWhenTheLoginSucceeds() async throws {
        let f = try await LoginFixture.make()
        defer { f.temp.remove() }
        let work = try await f.accounts.create(label: "Work")
        try f.fake.enqueue(FakeLine.loginOpening + ["#waitfile done", "#exit 0"])
        let logins = f.service()
        let reports = LoginReports()
        _ = try await logins.start(work.id, reports: reports)
        let directory = try checkedCapture(f)

        try f.fake.touch("done")
        #expect(await reports.wait(for: 1) == [.ended(.succeeded)])
        #expect(await gone(directory))
        #expect(f.scratchEntries.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func theCaptureGoesWhenTheLoginIsCancelledReplacedOrShutDown() async throws {
        let f = try await LoginFixture.make()
        defer { f.temp.remove() }
        let work = try await f.accounts.create(label: "Work")
        let logins = f.service()

        try f.fake.enqueue(FakeLine.loginOpening + ["#waitfile done", "#exit 0"])
        _ = try await logins.start(work.id, reports: LoginReports())
        let cancelled = try checkedCapture(f)
        _ = await logins.cancel(work.id)
        #expect(await gone(cancelled))

        try f.fake.enqueue(FakeLine.loginOpening + ["#waitfile done", "#exit 0"])
        _ = try await logins.start(work.id, reports: LoginReports())
        let replaced = try checkedCapture(f)
        try f.fake.enqueue(FakeLine.loginOpening + ["#waitfile done", "#exit 0"])
        _ = try await logins.start(work.id, reports: LoginReports())
        let replacing = try checkedCapture(f)
        #expect(replacing != replaced)
        #expect(await gone(replaced))
        #expect(FileManager.default.fileExists(atPath: replacing.path))

        await logins.shutdown()
        #expect(await gone(replacing))
        #expect(f.scratchEntries.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func theCaptureGoesWhenItsConnectionEndsAfterTheLink() async throws {
        let f = try await LoginFixture.make()
        defer { f.temp.remove() }
        let work = try await f.accounts.create(label: "Work")
        try f.fake.enqueue(["#browser \(FakeLine.loginLoopbackURL)"] + FakeLine.loginOpening + ["#waitfile done", "#exit 0"])
        let logins = f.service()
        let reports = LoginReports()
        let connection = UUID()
        #expect(try await logins.start(work.id, owner: connection, reports: reports) == FakeLine.loginLoopbackURL)
        let directory = try checkedCapture(f)

        await logins.connectionEnded(connection)
        #expect(await reports.wait(for: 1) == [.ended(.connectionLost)])
        #expect(await gone(directory))
        #expect(f.scratchEntries.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func theCaptureGoesWhenTheLifetimeRunsOutAfterTheLink() async throws {
        let f = try await LoginFixture.make()
        defer { f.temp.remove() }
        let work = try await f.accounts.create(label: "Work")
        try f.fake.enqueue(["#browser \(FakeLine.loginLoopbackURL)"] + FakeLine.loginOpening + ["#sleep 30"])
        let logins = f.service(lifetime: .milliseconds(300))
        let reports = LoginReports()
        #expect(try await logins.start(work.id, reports: reports) == FakeLine.loginLoopbackURL)
        let directory = try checkedCapture(f)

        #expect(await reports.wait(for: 1) == [.ended(.failed("The sign-in wasn't finished in time; try again."))])
        #expect(await gone(directory))
        #expect(f.scratchEntries.isEmpty)
        #expect(await TerminalProbe.eventually { f.registry.live.isEmpty })
    }

    // MARK: The scratch directory

    @Test func preparingTheScratchSweepsLeftoverCapturesOnly() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let manager = FileManager.default
        let scratch = temp.url.appending(path: "home/tmp/login", directoryHint: .isDirectory)
        let stale = scratch.appending(path: "percolator-login-0b5e4f1c", directoryHint: .isDirectory)
        try manager.createDirectory(at: stale, withIntermediateDirectories: true)
        try Data("https://example.com\n".utf8).write(to: stale.appending(path: "url"))
        try Data().write(to: scratch.appending(path: "percolator-login-file"))
        try Data("keep".utf8).write(to: scratch.appending(path: "notes.txt"))
        try manager.createDirectory(at: scratch.appending(path: "other"), withIntermediateDirectories: false)
        try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scratch.path) // not-an-executable

        try LoginBrowserCapture.prepareScratch(scratch)
        #expect(Set(try manager.contentsOfDirectory(atPath: scratch.path)) == ["notes.txt", "other"])
        let attributes = try manager.attributesOfItem(atPath: scratch.path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o700)

        // A missing scratch is made, private.
        let fresh = temp.url.appending(path: "fresh/tmp/login", directoryHint: .isDirectory)
        try LoginBrowserCapture.prepareScratch(fresh)
        let made = try manager.attributesOfItem(atPath: fresh.path)
        #expect((made[.posixPermissions] as? NSNumber)?.intValue == 0o700)
    }

    @Test(.timeLimit(.minutes(1)))
    func theDaemonSweepsItsOwnHomesScratchAtStartup() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let manager = FileManager.default
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        let other = PercolatorPaths(root: temp.url.appending(path: "other-home", directoryHint: .isDirectory))
        let stale = paths.loginScratchRoot.appending(path: "percolator-login-crashed", directoryHint: .isDirectory)
        let otherLive = other.loginScratchRoot.appending(path: "percolator-login-live", directoryHint: .isDirectory)
        try manager.createDirectory(at: stale, withIntermediateDirectories: true)
        try manager.createDirectory(at: otherLive, withIntermediateDirectories: true)
        try Data("keep".utf8).write(to: paths.loginScratchRoot.appending(path: "notes.txt"))
        #expect(paths.loginScratchRoot.path.hasPrefix(paths.root.path))

        let daemon = try await Daemon(paths: paths, version: "test", environment: StubClaude.environment)
        #expect(!manager.fileExists(atPath: stale.path))
        #expect(manager.fileExists(atPath: paths.loginScratchRoot.appending(path: "notes.txt").path))
        // Another daemon's home is never touched.
        #expect(manager.fileExists(atPath: otherLive.path))
        let attributes = try manager.attributesOfItem(atPath: paths.loginScratchRoot.path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o700)
        try await daemon.start()
        await daemon.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func theCaptureGoesWhenTheCLIExitsBeforeAnyLink() async throws {
        let f = try await LoginFixture.make()
        defer { f.temp.remove() }
        let work = try await f.accounts.create(label: "Work")
        try f.fake.enqueue(["#stderr Error: unknown option '--claudeai'", "#exit 2"])
        let logins = f.service()
        await expectAccountError(.launchFailed) { try await logins.start(work.id, reports: LoginReports()) }
        #expect(f.fake.launchBrowsers().first?.isEmpty == false)
        #expect(f.scratchEntries.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func theCaptureGoesWhenTheCLICantLaunch() async throws {
        let f = try await LoginFixture.make()
        defer { f.temp.remove() }
        let work = try await f.accounts.create(label: "Work")
        let broken = f.temp.url.appending(path: "not-executable")
        try Data("#!/bin/sh\n".utf8).write(to: broken)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: broken.path)
        let logins = f.service(binary: { broken })
        await expectAccountError(.launchFailed) { try await logins.start(work.id, reports: LoginReports()) }
        #expect(f.scratchEntries.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func aScratchDirectoryThatCantHoldTheCaptureFailsTheLaunch() async throws {
        let f = try await LoginFixture.make()
        defer { f.temp.remove() }
        let work = try await f.accounts.create(label: "Work")
        // A file where the scratch directory should be.
        try Data().write(to: LoginFixture.scratch(in: f.temp))
        let logins = f.service()
        await expectAccountError(.launchFailed) { try await logins.start(work.id, reports: LoginReports()) }
        #expect(f.fake.launches().isEmpty)
    }

    // MARK: Who asked

    @Test(.timeLimit(.minutes(1)))
    func accountServicePassesLoopbackToTheRunner() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let service = f.accountService()
        let work = try await service.create(label: "Work")
        let scenario = ["#browser \(FakeLine.loginLoopbackURL)"] + FakeLine.loginOpening + ["#waitfile done", "#exit 0"]

        try f.fake.enqueue(scenario)
        #expect(try await service.login(work.id, isNewAccount: false, connection: nil, loopback: false) == FakeLine.loginURL)
        try f.fake.enqueue(scenario)
        #expect(try await service.login(work.id, isNewAccount: false, connection: nil, loopback: true) == FakeLine.loginLoopbackURL)
        await service.cancelLogin(work.id)
    }

    @Test(.timeLimit(.minutes(1)))
    func aRequestWithoutAConnectionCountsAsLocal() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let handler = RequestHandler(
            manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals, accounts: f.accountService(),
            hostID: ManagerFixture.host, gate: .test
        )
        let work = try await f.accounts.create(label: "Work")
        try f.fake.enqueue(["#browser \(FakeLine.loginLoopbackURL)"] + FakeLine.loginOpening + ["#waitfile done", "#exit 0"])
        #expect(await handler.handle(.accountLogin(AccountLoginParams(accountID: work.id, isNewAccount: false))) == .accountLoginURL(FakeLine.loginLoopbackURL))
        _ = await handler.handle(.accountLoginCancel(AccountTarget(accountID: work.id)))
    }

    @Test(.timeLimit(.minutes(1)))
    func aRemoteConnectionGetsThePrintedLinkAndTheLocalSocketTheLoopbackOne() async throws {
        let m = try await ManagerFixture.make()
        defer { m.temp.remove() }
        let handler = RequestHandler(
            manager: m.manager, store: m.store, agents: m.agents, terminals: m.terminals, accounts: m.accountService(),
            hostID: ManagerFixture.host, gate: .test
        )
        let work = try await m.accounts.create(label: "Work")
        let f = try await RemoteFixture(gate: .test, serverHandler: handler)
        let scenario = ["#browser \(FakeLine.loginLoopbackURL)"] + FakeLine.loginOpening + ["#waitfile done", "#exit 0"]
        let login = Request.accountLogin(AccountLoginParams(accountID: work.id, isNewAccount: false))

        let key = Curve25519.KeyAgreement.PrivateKey()
        try await f.pair(key)
        let (remote, _, _) = try await f.remoteClient(key: key)
        try await remote.hello()
        try m.fake.enqueue(scenario)
        #expect(try await remote.request(login) == .accountLoginURL(FakeLine.loginURL))

        let local = try await f.local()
        try m.fake.enqueue(scenario)
        #expect(try await local.request(login) == .accountLoginURL(FakeLine.loginLoopbackURL))
        #expect(try await local.request(.accountLoginCancel(AccountTarget(accountID: work.id))) == .accepted)
        await f.finish()
    }
}
