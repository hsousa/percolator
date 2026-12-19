import Foundation
import Synchronization
import PercolatorProtocol
import Testing
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct LoginOutputTests {
    @Test func findsTheFirstLinkOnStdoutThenStderr() {
        #expect(LoginOutput(stdout: "visit: https://a.example/x?y=1 now", stderr: "https://b.example").url == "https://a.example/x?y=1")
        #expect(LoginOutput(stdout: "Opening...", stderr: "go to http://localhost:5555/callback\n").url == "http://localhost:5555/callback")
        #expect(LoginOutput(stdout: "no link here", stderr: "").url == nil)
    }

    @Test func aLinkStillArrivingIsNotTaken() {
        #expect(LoginOutput(stdout: "visit https://a.example/pa", stderr: "").url == nil)
        #expect(LoginOutput(stdout: "visit https://a.example/path\n", stderr: "").url == "https://a.example/path")
        #expect(LoginOutput(stdout: "visit https://a.example/path then", stderr: "").url == "https://a.example/path")
        // Once the streams ended, a link at the very end is whole.
        #expect(LoginOutput(stdout: "visit https://a.example/path", stderr: "", ended: true).url == "https://a.example/path")
        // A link arriving on stdout comes first: a complete one on stderr waits for it.
        #expect(LoginOutput(stdout: "visit https://a.example/pa", stderr: "https://b.example\n").url == nil)
        #expect(LoginOutput(stdout: "", stderr: "visit https://b.ex").url == nil)
    }

    @Test func stripsTerminalEscapes() {
        let output = LoginOutput(stdout: "\u{1B}[1mvisit\u{1B}[0m https://a.example/p\u{1B}[0m\n", stderr: "")
        #expect(output.url == "https://a.example/p")
        #expect(!output.text.contains("\u{1B}"))
    }

    @Test func stripsHyperlinkEscapes() {
        // OSC 8 hyperlinks, ended by ST (ESC \) or by BEL, around the visible link.
        let st = "\u{1B}]8;;https://a.example/p\u{1B}\\https://a.example/p\u{1B}]8;;\u{1B}\\\n"
        #expect(LoginOutput(stdout: "visit " + st, stderr: "").url == "https://a.example/p")
        let bel = "\u{1B}]8;id=1;https://a.example/q\u{07}https://a.example/q\u{1B}]8;;\u{07} then\n"
        let output = LoginOutput(stdout: "visit " + bel, stderr: "")
        #expect(output.url == "https://a.example/q")
        #expect(!output.text.contains("\u{1B}"))
        #expect(!output.text.contains("\u{07}"))
    }

    @Test func theRealCLIsNonInteractiveOutputGivesTheLinkAndAsksForTheCode() {
        // `claude auth login --claudeai` without a terminal: the link on one line, then the prompt at once, no newline.
        let link = "https://claude.com/cai/oauth/authorize?code=true&client_id=c&redirect_uri=https%3A%2F%2Fplatform.claude.com%2Foauth%2Fcode%2Fcallback"
        let output = LoginOutput(
            stdout: "Opening browser to sign in…\nIf the browser didn't open, visit: \(link)\nPaste code here if prompted > ", stderr: ""
        )
        #expect(output.url == link)
        #expect(output.asksForCode)
        #expect(output.promptCount == 1)
    }

    @Test func eachPromptCounts() {
        let prompt = "Paste code here if prompted > "
        #expect(LoginOutput(stdout: "Opening...\n", stderr: "").promptCount == 0)
        #expect(LoginOutput(stdout: "Opening...\n" + prompt + "\nInvalid code\n" + prompt, stderr: "").promptCount == 2)
    }

    @Test func theTailLeavesThePastePromptOut() {
        let output = LoginOutput(stdout: "Opening...\nPaste code here if prompted > Error: invalid code\n", stderr: "")
        #expect(output.tail == "Opening...\nError: invalid code")
        #expect(LoginOutput(stdout: "Paste code here if prompted > ", stderr: "").tail == "")
    }

    @Test(arguments: ["Paste code here if prompted > ", "Paste code here if prompted", "Enter the code from the browser:", "AUTHORIZATION CODE:"])
    func readsThePastePrompt(_ prompt: String) {
        #expect(LoginOutput(stdout: "Opening...\n" + prompt, stderr: "").asksForCode)
    }

    @Test func aLinkNeverReadsAsThePastePrompt() {
        #expect(!LoginOutput(stdout: "visit https://claude.ai/oauth?mode=paste_authorization_code", stderr: "").asksForCode)
        #expect(!LoginOutput(stdout: "Opening your browser to sign in...", stderr: "").asksForCode)
    }

    @Test func theTailIsTheLastThreeNonEmptyLinesWithoutALink() {
        let output = LoginOutput(stdout: "one\n\ntwo\nvisit https://a.example\n", stderr: "three\n  four  \n")
        #expect(output.tail == "two\nthree\nfour")
        #expect(LoginOutput(stdout: "https://a.example", stderr: "").tail == "")
    }
}

@Suite(.timeLimit(.minutes(1))) struct AccountLoginServiceTests {
    @Test func theEnvironmentIsTheShellsWithoutNestingMarkersPlusTheAccountAndAWideTerminal() {
        let environment = AccountLoginService.environment(
            base: [
                "PATH": "/usr/bin", "CLAUDECODE": "1", "CLAUDE_CODE_ENTRYPOINT": "cli",
                AccountEnvironment.configVariable: "/elsewhere", "COLUMNS": "80",
            ],
            overlay: [AccountEnvironment.configVariable: "/acct/config", AccountEnvironment.credentialVariable: "/acct"]
        )
        #expect(environment == [
            "PATH": "/usr/bin", AccountEnvironment.configVariable: "/acct/config", AccountEnvironment.credentialVariable: "/acct",
            "COLUMNS": "10000",
        ])
    }

    @Test(.timeLimit(.minutes(1)))
    func runsAuthLoginUnderTheAccountInItsDirectoryAndReturnsTheLink() async throws {
        let f = try await LoginFixture.make()
        defer { f.temp.remove() }
        let work = try await f.accounts.create(label: "Work")
        try f.fake.enqueue(FakeLine.loginOpening + ["#waitfile done", "Login successful.", "#exit 0"])
        let logins = f.service()
        let reports = LoginReports()

        #expect(try await logins.start(work.id, reports: reports) == FakeLine.loginURL)
        #expect(await logins.isRunning(work.id))
        #expect(f.registry.live.count == 1)
        #expect(f.fake.launches() == [AccountLoginService.arguments])
        let config = await f.accounts.configDirectory(work.id).path
        let credentials = await f.accounts.credentialDirectory(work.id).path
        #expect(f.fake.launchEnvironments() == [[AccountEnvironment.configVariable: config, AccountEnvironment.credentialVariable: credentials]])
        let directory = try #require(f.fake.launchDirectories().first)
        #expect(URL(fileURLWithPath: directory).resolvingSymlinksInPath().path == f.temp.url.resolvingSymlinksInPath().path)
        #expect(reports.all.isEmpty)

        try f.fake.touch("done")
        #expect(await reports.wait(for: 1) == [.ended(.succeeded)])
        #expect(await !logins.isRunning(work.id))
        #expect(await TerminalProbe.eventually { f.registry.live.isEmpty })
    }

    @Test(.timeLimit(.minutes(1)))
    func theLinkMayComeOnStderr() async throws {
        let f = try await LoginFixture.make()
        defer { f.temp.remove() }
        let work = try await f.accounts.create(label: "Work")
        try f.fake.enqueue(["#stderr Visit \(FakeLine.loginURL) to sign in", "#waitfile done", "#exit 0"])
        let logins = f.service()
        #expect(try await logins.start(work.id, reports: LoginReports()) == FakeLine.loginURL)
        _ = await logins.cancel(work.id)
    }

    @Test(.timeLimit(.minutes(1)))
    func thePastePromptAsksForTheCodeOnceAndTheCodeReachesStdin() async throws {
        let f = try await LoginFixture.make()
        defer { f.temp.remove() }
        let work = try await f.accounts.create(label: "Work")
        try f.fake.enqueue(FakeLine.loginOpening + [
            "#partial Paste code here if prompted > ", "#stderr Paste code here if prompted > ", "#await", "#exit 0",
        ])
        let logins = f.service()
        let reports = LoginReports()
        _ = try await logins.start(work.id, reports: reports)

        // The prompt printed twice before any code asks once.
        #expect(await reports.wait(for: 1) == [.needsCode])
        // Submit only once the service has read both copies of the prompt, so its baseline holds them.
        #expect(await TerminalProbe.eventually { await logins.promptCount(work.id) == 2 })
        #expect(reports.all == [.needsCode])
        try await logins.submitCode(work.id, code: "  abc#123 \n")
        #expect(try await f.fake.waitForStdin(count: 1) == ["abc#123"])
        #expect(await reports.wait(for: 2) == [.needsCode, .ended(.succeeded)])
    }

    @Test(.timeLimit(.minutes(1)))
    func aWrongCodeThatBringsThePromptBackAsksAgainOncePerSubmit() async throws {
        let f = try await LoginFixture.make()
        defer { f.temp.remove() }
        let work = try await f.accounts.create(label: "Work")
        try f.fake.enqueue(FakeLine.loginOpening + [
            "#partial Paste code here if prompted > ", "#await",
            "Invalid code.", "#partial Paste code here if prompted > ", "#partial Paste code here if prompted > ", "#await",
            "#exit 0",
        ])
        let logins = f.service()
        let reports = LoginReports()
        _ = try await logins.start(work.id, reports: reports)
        #expect(await reports.wait(for: 1) == [.needsCode])

        try await logins.submitCode(work.id, code: "wrong")
        // Asked again: reported once, however often the prompt shows.
        #expect(await reports.wait(for: 2) == [.needsCode, .needsCode])
        // Both prompts the CLI printed after the wrong code are read before the next submit takes its baseline.
        #expect(await TerminalProbe.eventually { await logins.promptCount(work.id) == 3 })
        #expect(reports.all == [.needsCode, .needsCode])

        try await logins.submitCode(work.id, code: "right")
        #expect(try await f.fake.waitForStdin(count: 2) == ["wrong", "right"])
        #expect(await reports.wait(for: 3) == [.needsCode, .needsCode, .ended(.succeeded)])
    }

    @Test(.timeLimit(.minutes(1)))
    func submitCodeNeedsARunningLoginAndARealCode() async throws {
        let f = try await LoginFixture.make()
        defer { f.temp.remove() }
        let work = try await f.accounts.create(label: "Work")
        let logins = f.service()
        await expectAccountError(.invalidRequest) { try await logins.submitCode(work.id, code: "abc") }

        try f.fake.enqueue(FakeLine.loginOpening + ["#waitfile done", "#exit 0"])
        _ = try await logins.start(work.id, reports: LoginReports())
        await expectAccountError(.invalidRequest) { try await logins.submitCode(work.id, code: "   ") }
        await expectAccountError(.invalidRequest) { try await logins.submitCode(work.id, code: "a\nb") }
        _ = await logins.cancel(work.id)
    }

    @Test(.timeLimit(.minutes(1)))
    func aNonZeroExitFailsWithTheOutputTail() async throws {
        let f = try await LoginFixture.make()
        defer { f.temp.remove() }
        let work = try await f.accounts.create(label: "Work")
        try f.fake.enqueue(FakeLine.loginOpening + ["#waitfile done", "#stderr Error: invalid code", "#exit 1"])
        let logins = f.service()
        let reports = LoginReports()
        _ = try await logins.start(work.id, reports: reports)
        try f.fake.touch("done")
        #expect(await reports.wait(for: 1) == [.ended(.failed("Opening your browser to sign in...\nError: invalid code"))])
        #expect(await TerminalProbe.eventually { f.registry.live.isEmpty })
    }

    @Test(.timeLimit(.minutes(1)))
    func aSilentFailureNamesTheExitStatus() async throws {
        let f = try await LoginFixture.make()
        defer { f.temp.remove() }
        let work = try await f.accounts.create(label: "Work")
        try f.fake.enqueue([FakeLine.loginURL, "#waitfile done", "#exit 3"])
        let logins = f.service()
        let reports = LoginReports()
        _ = try await logins.start(work.id, reports: reports)
        try f.fake.touch("done")
        #expect(await reports.wait(for: 1) == [.ended(.failed("Login failed (exit status 3)."))])
    }

    @Test(.timeLimit(.minutes(1)))
    func aKilledLoginNamesTheSignal() async throws {
        let f = try await LoginFixture.make()
        defer { f.temp.remove() }
        let work = try await f.accounts.create(label: "Work")
        try f.fake.enqueue([FakeLine.loginURL, "#waitfile done", "#signal 9"])
        let logins = f.service()
        let reports = LoginReports()
        _ = try await logins.start(work.id, reports: reports)
        try f.fake.touch("done")
        #expect(await reports.wait(for: 1) == [.ended(.failed("Login failed (signal 9)."))])
    }

    /// A CLI gone before its link with nothing printed says how it went (#778): the only trace of what ended it.
    @Test(.timeLimit(.minutes(1)), arguments: [("#exit 3", "exit status 3"), ("#signal 9", "signal 9")])
    func aSilentEndBeforeTheLinkNamesTheTermination(step: String, termination: String) async throws {
        let f = try await LoginFixture.make()
        defer { f.temp.remove() }
        let work = try await f.accounts.create(label: "Work")
        try f.fake.enqueue([step])
        let logins = f.service()
        let failure = await #expect(throws: ProtocolError.self) { try await logins.start(work.id, reports: LoginReports()) }
        #expect(failure?.code == .launchFailed)
        #expect(failure?.message == "claude exited before it printed a sign-in link (\(termination)).")
        #expect(await TerminalProbe.eventually { f.registry.live.isEmpty })
    }

    @Test(.timeLimit(.minutes(1)))
    func anEndBeforeTheLinkWithOutputFailsWithTheTail() async throws {
        let f = try await LoginFixture.make()
        defer { f.temp.remove() }
        let work = try await f.accounts.create(label: "Work")
        try f.fake.enqueue(["#stderr Error: no network", "#exit 1"])
        let logins = f.service()
        let failure = await #expect(throws: ProtocolError.self) { try await logins.start(work.id, reports: LoginReports()) }
        #expect(failure?.message == "Error: no network")
    }

    @Test(.timeLimit(.minutes(1)))
    func noLinkInTimeFailsWithTheTailAndKillsTheProcess() async throws {
        let f = try await LoginFixture.make()
        defer { f.temp.remove() }
        let work = try await f.accounts.create(label: "Work")
        try f.fake.enqueue(["Starting up", "#sleep 30"])
        let logins = f.service(urlTimeout: .seconds(2))
        let reports = LoginReports()
        do {
            _ = try await logins.start(work.id, reports: reports)
            Issue.record("expected launchFailed")
        } catch let error as ProtocolError {
            #expect(error.code == .launchFailed)
            #expect(error.message.contains("Starting up"))
        }
        #expect(await !logins.isRunning(work.id))
        #expect(await TerminalProbe.eventually { f.registry.live.isEmpty })
        #expect(reports.all.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func anExitBeforeTheLinkFailsWithTheTail() async throws {
        let f = try await LoginFixture.make()
        defer { f.temp.remove() }
        let work = try await f.accounts.create(label: "Work")
        try f.fake.enqueue(["#stderr Error: unknown option '--claudeai'", "#exit 2"])
        let logins = f.service()
        do {
            _ = try await logins.start(work.id, reports: LoginReports())
            Issue.record("expected launchFailed")
        } catch let error as ProtocolError {
            #expect(error == ProtocolError(code: .launchFailed, message: "Error: unknown option '--claudeai'"))
        }
        #expect(await !logins.isRunning(work.id))
    }

    @Test func aMissingBinaryFailsWithoutSpawning() async throws {
        let f = try await LoginFixture.make()
        defer { f.temp.remove() }
        let work = try await f.accounts.create(label: "Work")
        await expectAccountError(.launchFailed) { try await f.service(missingBinary: true).start(work.id, reports: LoginReports()) }
        #expect(f.registry.live.isEmpty)
    }

    @Test func unknownAndForeignSystemAccountsAreRefused() async throws {
        let f = try await LoginFixture.make()
        defer { f.temp.remove() }
        let logins = f.service()
        await expectAccountError(.accountUnavailable) { try await logins.start("ghost", reports: LoginReports()) }
        await expectAccountError(.accountUnavailable) { try await logins.start("default:codex", reports: LoginReports()) }
        #expect(f.fake.launches().isEmpty)
    }

    /// ADR 0054: System signs in fresh, in its own Percolator-owned home.
    @Test(.timeLimit(.minutes(1)))
    func theSystemAccountSignsInUnderItsOwnHome() async throws {
        let f = try await LoginFixture.make()
        defer { f.temp.remove() }
        try f.fake.enqueue(FakeLine.loginOpening + ["Login successful.", "#exit 0"])
        let logins = f.service()
        let reports = LoginReports()
        #expect(try await logins.start(Account.defaultID, reports: reports) == FakeLine.loginURL)
        #expect(await reports.wait(for: 1) == [.ended(.succeeded)])
        let home = await f.accounts.systemDirectory(.claude)
        #expect(f.fake.launchEnvironments() == [[
            AccountEnvironment.configVariable: home.appending(path: "config", directoryHint: .isDirectory).path,
            AccountEnvironment.credentialVariable: home.path,
        ]])
        #expect(await TerminalProbe.eventually { f.registry.live.isEmpty })
    }

    @Test(.timeLimit(.minutes(1)))
    func aSecondLoginReplacesTheFirst() async throws {
        let f = try await LoginFixture.make()
        defer { f.temp.remove() }
        let work = try await f.accounts.create(label: "Work")
        let logins = f.service()
        let first = LoginReports(), second = LoginReports()
        try f.fake.enqueue(FakeLine.loginOpening + ["#waitfile done", "#exit 0"])
        _ = try await logins.start(work.id, reports: first)
        try f.fake.enqueue(FakeLine.loginOpening + ["#waitfile done", "#exit 0"])
        _ = try await logins.start(work.id, reports: second)

        #expect(await first.wait(for: 1) == [.ended(.replaced)])
        #expect(await TerminalProbe.eventually { f.registry.live.count == 1 })
        try f.fake.touch("done")
        #expect(await second.wait(for: 1) == [.ended(.succeeded)])
        #expect(await TerminalProbe.eventually { f.registry.live.isEmpty })
    }

    @Test(.timeLimit(.minutes(1)))
    func aLoginReplacedBeforeItsLinkIsInterrupted() async throws {
        let f = try await LoginFixture.make()
        defer { f.temp.remove() }
        let work = try await f.accounts.create(label: "Work")
        let logins = f.service()
        try f.fake.enqueue(["#sleep 30"])
        let waiting = Task { try await logins.start(work.id, reports: LoginReports()) }
        let firstScenario = f.fake.directory.appending(path: "001.scenario").path
        #expect(await TerminalProbe.eventually { !FileManager.default.fileExists(atPath: firstScenario) })
        try f.fake.enqueue(FakeLine.loginOpening + ["#waitfile done", "#exit 0"])
        _ = try await logins.start(work.id, reports: LoginReports())

        do {
            _ = try await waiting.value
            Issue.record("expected the first login to be interrupted")
        } catch let error as AccountLoginService.Interrupted {
            #expect(error.end == .replaced)
        }
        #expect(await TerminalProbe.eventually { f.registry.live.count == 1 })
        _ = await logins.cancel(work.id)
    }

    @Test(.timeLimit(.minutes(1)))
    func cancelKillsTheLoginAndReportsCancelled() async throws {
        let f = try await LoginFixture.make()
        defer { f.temp.remove() }
        let work = try await f.accounts.create(label: "Work")
        try f.fake.enqueue(FakeLine.loginOpening + ["#waitfile done", "#exit 0"])
        let logins = f.service()
        let reports = LoginReports()
        _ = try await logins.start(work.id, reports: reports)

        #expect(await logins.cancel(work.id))
        #expect(reports.all == [.ended(.cancelled)])
        #expect(await !logins.isRunning(work.id))
        #expect(await TerminalProbe.eventually { f.registry.live.isEmpty })
        #expect(await !logins.cancel(work.id))
    }

    @Test(.timeLimit(.minutes(1)))
    func cancelBeforeTheLinkInterruptsStart() async throws {
        let f = try await LoginFixture.make()
        defer { f.temp.remove() }
        let work = try await f.accounts.create(label: "Work")
        try f.fake.enqueue(["#sleep 30"])
        let logins = f.service()
        let reports = LoginReports()
        let waiting = Task { try await logins.start(work.id, reports: reports) }
        #expect(await TerminalProbe.eventually { f.registry.live.count == 1 })
        #expect(await logins.cancel(work.id))
        do {
            _ = try await waiting.value
            Issue.record("expected an interruption")
        } catch let error as AccountLoginService.Interrupted {
            #expect(error.end == .cancelled)
        }
        #expect(reports.all.isEmpty)
        #expect(await TerminalProbe.eventually { f.registry.live.isEmpty })
    }

    @Test(.timeLimit(.minutes(1)))
    func aConnectionEndingCancelsOnlyTheLoginsItOwns() async throws {
        let f = try await LoginFixture.make()
        defer { f.temp.remove() }
        let work = try await f.accounts.create(label: "Work")
        let home = try await f.accounts.create(label: "Home")
        let logins = f.service()
        let owned = LoginReports(), unowned = LoginReports()
        let connection = UUID()
        try f.fake.enqueue(FakeLine.loginOpening + ["#waitfile done", "#exit 0"])
        _ = try await logins.start(work.id, owner: connection, reports: owned)
        try f.fake.enqueue(FakeLine.loginOpening + ["#waitfile done", "#exit 0"])
        _ = try await logins.start(home.id, owner: nil, reports: unowned)

        await logins.connectionEnded(UUID())
        #expect(await logins.isRunning(work.id))
        await logins.connectionEnded(connection)
        #expect(owned.all == [.ended(.connectionLost)])
        #expect(await !logins.isRunning(work.id))
        #expect(await logins.isRunning(home.id))
        _ = await logins.cancel(home.id)
    }

    @Test(.timeLimit(.minutes(1)))
    func shutdownKillsEveryLoginAndRefusesNewOnes() async throws {
        let f = try await LoginFixture.make()
        defer { f.temp.remove() }
        let work = try await f.accounts.create(label: "Work")
        let home = try await f.accounts.create(label: "Home")
        let logins = f.service()
        let linked = LoginReports()
        let connection = UUID()
        try f.fake.enqueue(FakeLine.loginOpening + ["#waitfile done", "#exit 0"])
        _ = try await logins.start(work.id, owner: connection, reports: linked)
        try f.fake.enqueue(["#sleep 30"])
        let waiting = Task { try await logins.start(home.id, reports: LoginReports()) }
        #expect(await TerminalProbe.eventually { f.registry.live.count == 2 })

        await logins.beginShutdown()
        // A connection closing because the daemon stops is not a client giving up.
        await logins.connectionEnded(connection)
        #expect(await logins.isRunning(work.id))
        await logins.shutdown()
        #expect(linked.all == [.ended(.shutdown)])
        do {
            _ = try await waiting.value
            Issue.record("expected an interruption")
        } catch let error as AccountLoginService.Interrupted {
            #expect(error.end == .shutdown)
        }
        #expect(await TerminalProbe.eventually { f.registry.live.isEmpty })
        do {
            _ = try await logins.start(work.id, reports: LoginReports())
            Issue.record("expected a refusal")
        } catch let error as AccountLoginService.Interrupted {
            #expect(error.end == .shutdown)
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func aLoginNobodyFinishesFailsAfterItsLifetime() async throws {
        let f = try await LoginFixture.make()
        defer { f.temp.remove() }
        let work = try await f.accounts.create(label: "Work")
        try f.fake.enqueue(FakeLine.loginOpening + ["#sleep 30"])
        let logins = f.service(lifetime: .milliseconds(300))
        let reports = LoginReports()
        _ = try await logins.start(work.id, reports: reports)
        #expect(await reports.wait(for: 1) == [.ended(.failed("The sign-in wasn't finished in time; try again."))])
        #expect(await TerminalProbe.eventually { f.registry.live.isEmpty })
    }

    @Test(.timeLimit(.minutes(1)))
    func aLinkSplitAcrossWritesIsReturnedWhole() async throws {
        let f = try await LoginFixture.make()
        defer { f.temp.remove() }
        let work = try await f.accounts.create(label: "Work")
        let split = FakeLine.loginURL.index(FakeLine.loginURL.startIndex, offsetBy: 30)
        try f.fake.enqueue([
            "#partial visit \(FakeLine.loginURL[..<split])", "#sleep 0.4", String(FakeLine.loginURL[split...]), "#waitfile done", "#exit 0",
        ])
        let logins = f.service()
        #expect(try await logins.start(work.id, reports: LoginReports()) == FakeLine.loginURL)
        _ = await logins.cancel(work.id)
    }

    @Test func theEndsMapToRemovalAndToTheRequestsError() {
        let ends: [AccountLoginService.End] = [.succeeded, .failed("Boom"), .cancelled, .connectionLost, .replaced, .accountRemoved, .shutdown]
        #expect(ends.filter(\.removesNewAccount) == [.failed("Boom"), .cancelled, .connectionLost])
        #expect(ends.map(\.interruption) == [
            ProtocolError(code: .internalError, message: "The sign-in ended before it handed out a link."),
            ProtocolError(code: .launchFailed, message: "Boom"),
            ProtocolError(code: .launchFailed, message: "The sign-in was cancelled."),
            ProtocolError(code: .launchFailed, message: "The sign-in was cancelled."),
            ProtocolError(code: .launchFailed, message: "Another sign-in for this account started."),
            ProtocolError(code: .accountUnavailable, message: "The account was removed."),
            ProtocolError(code: .launchFailed, message: "Percolator is shutting down."),
        ])
    }

    @Test(.timeLimit(.minutes(1)))
    func anAbandonedRequestEndsItsLoginAsConnectionLost() async throws {
        let f = try await LoginFixture.make()
        defer { f.temp.remove() }
        let work = try await f.accounts.create(label: "Work")
        try f.fake.enqueue(["#sleep 30"])
        let logins = f.service()
        let reports = LoginReports()
        let waiting = Task { try await logins.start(work.id, reports: reports) }
        #expect(await TerminalProbe.eventually { f.registry.live.count == 1 })
        waiting.cancel()
        do {
            _ = try await waiting.value
            Issue.record("expected an interruption")
        } catch let error as AccountLoginService.Interrupted {
            #expect(error.end == .connectionLost)
        }
        #expect(await !logins.isRunning(work.id))
        #expect(await TerminalProbe.eventually { f.registry.live.isEmpty })
        #expect(reports.all.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func aRequestCancelledByTheDaemonStoppingEndsAsShutdown() async throws {
        let f = try await LoginFixture.make()
        defer { f.temp.remove() }
        let work = try await f.accounts.create(label: "Work")
        try f.fake.enqueue(["#sleep 30"])
        let logins = f.service()
        let waiting = Task { try await logins.start(work.id, reports: LoginReports()) }
        #expect(await TerminalProbe.eventually { f.registry.live.count == 1 })
        await logins.beginShutdown()
        waiting.cancel()
        do {
            _ = try await waiting.value
            Issue.record("expected an interruption")
        } catch let error as AccountLoginService.Interrupted {
            #expect(error.end == .shutdown)
        }
        #expect(await TerminalProbe.eventually { f.registry.live.isEmpty })
    }

    @Test(.timeLimit(.minutes(1)))
    func aStartThatCantLaunchLeavesTheRunningLoginAlone() async throws {
        let f = try await LoginFixture.make()
        defer { f.temp.remove() }
        let work = try await f.accounts.create(label: "Work")
        let broken = f.temp.url.appending(path: "not-executable")
        try Data("#!/bin/sh\n".utf8).write(to: broken)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: broken.path)
        let binary = Mutex(f.fake.executable)
        let logins = f.service(binary: { binary.withLock { $0 } })
        let running = LoginReports()
        try f.fake.enqueue(FakeLine.loginOpening + ["#waitfile done", "#exit 0"])
        _ = try await logins.start(work.id, reports: running)

        binary.withLock { $0 = broken }
        await expectAccountError(.launchFailed) { try await logins.start(work.id, reports: LoginReports()) }
        #expect(await logins.isRunning(work.id))
        #expect(f.registry.live.count == 1)
        #expect(running.all.isEmpty)

        try f.fake.touch("done")
        #expect(await running.wait(for: 1) == [.ended(.succeeded)])
    }

    @Test(.timeLimit(.minutes(1)))
    func submitCodeWaitsForTheLink() async throws {
        let f = try await LoginFixture.make()
        defer { f.temp.remove() }
        let work = try await f.accounts.create(label: "Work")
        try f.fake.enqueue(["#sleep 30"])
        let logins = f.service()
        let waiting = Task { try await logins.start(work.id, reports: LoginReports()) }
        #expect(await TerminalProbe.eventually { f.registry.live.count == 1 })
        await expectAccountError(.invalidRequest) { try await logins.submitCode(work.id, code: "abc") }
        #expect(await logins.cancel(work.id))
        _ = try? await waiting.value
        #expect(f.fake.stdinLines().isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func submitCodeFailsOnceTheCLIStopsReadingOrExits() async throws {
        let f = try await LoginFixture.make()
        defer { f.temp.remove() }
        let work = try await f.accounts.create(label: "Work")
        try f.fake.enqueue(FakeLine.loginOpening + ["#closestdin", "#waitfile done", "#exit 0"])
        let logins = f.service()
        let reports = LoginReports()
        _ = try await logins.start(work.id, reports: reports)

        // Writes succeed until the fake has closed its stdin.
        var refusal: ProtocolError?
        _ = try await waitFor {
            do {
                try await logins.submitCode(work.id, code: "abc")
                return false
            } catch let error as ProtocolError {
                refusal = error
                return true
            }
        }
        #expect(refusal == ProtocolError(code: .invalidRequest, message: "The sign-in has already ended."))

        try f.fake.touch("done")
        #expect(await reports.wait(for: 1) == [.ended(.succeeded)])
        do {
            try await logins.submitCode(work.id, code: "abc")
            Issue.record("expected a refusal")
        } catch let error as ProtocolError {
            #expect(error == ProtocolError(code: .invalidRequest, message: "No sign-in is running for this account."))
        }
    }

    /// A login whose binary resolution `gate` holds, started in a task, once it is waiting there.
    private func startHeld(
        _ logins: AccountLoginService, _ account: AccountID, owner: UUID? = nil, gate: Gate, entered: Int = 1
    ) async -> Task<String, any Error> {
        let task = Task { try await logins.start(account, owner: owner, reports: LoginReports()) }
        #expect(await TerminalProbe.eventually { gate.entered == entered })
        return task
    }

    private func expectInterrupted(_ task: Task<String, any Error>, _ end: AccountLoginService.End, sourceLocation: SourceLocation = #_sourceLocation) async {
        do {
            _ = try await task.value
            Issue.record("expected an interruption", sourceLocation: sourceLocation)
        } catch let error as AccountLoginService.Interrupted {
            #expect(error.end == end, sourceLocation: sourceLocation)
        } catch {
            Issue.record("unexpected error \(error)", sourceLocation: sourceLocation)
        }
    }

    private func heldService(_ f: LoginFixture, gate: Gate) -> AccountLoginService {
        let executable = f.fake.executable
        return f.service(binary: {
            await gate.wait()
            return executable
        })
    }

    @Test(.timeLimit(.minutes(1)), arguments: [AccountLoginService.End.cancelled, .accountRemoved])
    func cancellingAStartStillResolvingLaunchesNothing(_ end: AccountLoginService.End) async throws {
        let f = try await LoginFixture.make()
        defer { f.temp.remove() }
        let work = try await f.accounts.create(label: "Work")
        let gate = Gate()
        let logins = heldService(f, gate: gate)
        let waiting = await startHeld(logins, work.id, gate: gate)

        #expect(await logins.cancel(work.id, because: end))
        gate.open()
        await expectInterrupted(waiting, end)
        #expect(f.fake.launches().isEmpty)
        #expect(f.registry.live.isEmpty)
        #expect(await !logins.isRunning(work.id))
        #expect(await !logins.cancel(work.id))
    }

    @Test(.timeLimit(.minutes(1)))
    func shutdownDuringResolutionLaunchesNothing() async throws {
        let f = try await LoginFixture.make()
        defer { f.temp.remove() }
        let work = try await f.accounts.create(label: "Work")
        let gate = Gate()
        let logins = heldService(f, gate: gate)
        let waiting = await startHeld(logins, work.id, gate: gate)

        await logins.shutdown()
        gate.open()
        await expectInterrupted(waiting, .shutdown)
        #expect(f.fake.launches().isEmpty)
        #expect(f.registry.live.isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func aConnectionEndingDuringResolutionStopsOnlyItsStart() async throws {
        let f = try await LoginFixture.make()
        defer { f.temp.remove() }
        let work = try await f.accounts.create(label: "Work")
        let home = try await f.accounts.create(label: "Home")
        let gate = Gate()
        let logins = heldService(f, gate: gate)
        let connection = UUID()
        let owned = await startHeld(logins, work.id, owner: connection, gate: gate)
        let unowned = await startHeld(logins, home.id, gate: gate, entered: 2)

        await logins.connectionEnded(connection)
        try f.fake.enqueue(FakeLine.loginOpening + ["#waitfile done", "#exit 0"])
        gate.open()
        await expectInterrupted(owned, .connectionLost)
        #expect(try await unowned.value == FakeLine.loginURL)
        #expect(f.fake.launches().count == 1)
        #expect(await logins.isRunning(home.id))
        _ = await logins.cancel(home.id)
    }

    @Test(.timeLimit(.minutes(1)))
    func aNewerStartReplacesOneStillResolving() async throws {
        let f = try await LoginFixture.make()
        defer { f.temp.remove() }
        let work = try await f.accounts.create(label: "Work")
        let gate = Gate()
        let logins = heldService(f, gate: gate)
        let first = await startHeld(logins, work.id, gate: gate)
        let second = await startHeld(logins, work.id, gate: gate, entered: 2)

        try f.fake.enqueue(FakeLine.loginOpening + ["#waitfile done", "#exit 0"])
        gate.open()
        await expectInterrupted(first, .replaced)
        #expect(try await second.value == FakeLine.loginURL)
        #expect(f.fake.launches().count == 1)
        _ = await logins.cancel(work.id)
    }

    /// A request cancelled while its start resolves (its connection went) launches nothing.
    @Test(.timeLimit(.minutes(1)))
    func aRequestCancelledWhileResolvingLaunchesNothing() async throws {
        let f = try await LoginFixture.make()
        defer { f.temp.remove() }
        let work = try await f.accounts.create(label: "Work")
        // Any launch attempt fails loudly (`launchFailed`): the binary it resolves to isn't executable.
        let broken = f.temp.url.appending(path: "not-executable")
        try Data("#!/bin/sh\n".utf8).write(to: broken)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: broken.path)
        let gate = Gate()
        let logins = f.service(binary: {
            await gate.wait()
            return broken
        })
        let waiting = await startHeld(logins, work.id, gate: gate)

        waiting.cancel()
        gate.open()
        await expectInterrupted(waiting, .connectionLost)
        #expect(f.fake.launches().isEmpty)
        #expect(f.registry.live.isEmpty)
        #expect(await !logins.isRunning(work.id))
    }

    /// Stopping a login from a cancelled task (a `cancel` request whose connection went) still gives it its grace and
    /// unregisters its group: the stop runs outside the caller's cancellation.
    @Test(.timeLimit(.minutes(1)))
    func aCancelFromACancelledTaskStillStopsTheLoginGracefully() async throws {
        let f = try await LoginFixture.make()
        defer { f.temp.remove() }
        let work = try await f.accounts.create(label: "Work")
        try f.fake.enqueue(["#trapterm"] + FakeLine.loginOpening + ["#waitfile done", "#exit 0"])
        let logins = f.service()
        let reports = LoginReports()
        _ = try await logins.start(work.id, reports: reports)

        let cancelling = Task { await logins.cancel(work.id) }
        cancelling.cancel()
        #expect(await cancelling.value)
        #expect(await reports.wait(for: 1) == [.ended(.cancelled)])
        #expect(await TerminalProbe.eventually { f.registry.live.isEmpty })
        #expect(f.fake.termHandled)
    }

}
