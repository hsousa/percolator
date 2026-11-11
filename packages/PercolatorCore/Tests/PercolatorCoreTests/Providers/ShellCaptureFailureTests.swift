import Foundation
import Testing
@testable import PercolatorCore

/// Why a login-shell capture failed (#455): each failure has a kind (logged with its duration) and `known()` carries the
/// last one, so the supervisor can tell a fallback from a capture and retry.
extension ShellEnvironmentTests {
    @Test(.timeLimit(.minutes(1)))
    func aHangingShellIsATimeout() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let shell = try fakeShell(in: temp, body: "sleep 600")
        let clock = ManualClock()
        async let result = ShellEnvironment(shell: shell, timeout: .milliseconds(300), clock: clock).captureResult()
        await clock.waitForSleepers(1)
        clock.advance(by: .milliseconds(300))
        #expect(await result.failure == .timedOut)
    }

    @Test(.timeLimit(.minutes(1)))
    func aNonZeroExitIsAnExitFailure() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let shell = try fakeShell(in: temp, body: #"eval "$4"; exit 3"#)
        #expect(await ShellEnvironment(shell: shell).captureResult().failure == .exited(.exited(3)))
    }

    @Test(.timeLimit(.minutes(1)))
    func aShellThatPrintsNoMarkerIsNoMarker() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let shell = try fakeShell(in: temp, body: "echo hello; exit 0")
        #expect(await ShellEnvironment(shell: shell).captureResult().failure == .noMarker)
    }

    @Test(.timeLimit(.minutes(1)))
    func invalidBase64IsUndecodable() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let shell = try fakeShell(in: temp, body: "printf '\\n%s!!not base64!!\\n' \(ShellEnvironment.marker)")
        #expect(await ShellEnvironment(shell: shell).captureResult().failure == .undecodable)
    }

    @Test(.timeLimit(.minutes(1)))
    func aMissingShellIsALaunchFailure() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let missing = temp.url.appending(path: "no-such-shell").path
        guard case .launch = await ShellEnvironment(shell: missing).captureResult().failure else {
            Issue.record("expected a launch failure")
            return
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func knownCarriesTheLastFailureUntilACaptureSucceeds() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let flag = temp.url.appending(path: "ran").path
        let shell = try fakeShell(in: temp, body: #"if [ ! -e '\#(flag)' ]; then touch '\#(flag)'; exit 1; fi; eval "$4""#)
        let clock = TestClock()
        let environment = ShellEnvironment(shell: shell, startupFiles: [], retryAfter: .seconds(30), now: { clock.now })
        #expect(await environment.known().failure == nil)
        _ = await environment.environment()
        #expect(await environment.known().failure == .exited(.exited(1)))
        clock.advance(.seconds(31))
        _ = await environment.environment()
        #expect(await environment.known().failure == nil)
    }

    /// `providers.check` (#457): a current capture is taken again after `invalidate()`; meanwhile `known()` still answers the
    /// last one, not current.
    @Test(.timeLimit(.minutes(1)))
    func invalidateMakesTheNextEnvironmentCaptureAgain() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let count = temp.url.appending(path: "count").path
        let shell = try fakeShell(in: temp, body: #"echo x >> '\#(count)'; eval "$4""#)
        let environment = ShellEnvironment(shell: shell, startupFiles: [])
        _ = await environment.environment()
        _ = await environment.environment()
        #expect(try String(contentsOfFile: count, encoding: .utf8).split(separator: "\n").count == 1)
        #expect(await environment.known().isCurrent)

        await environment.invalidate()
        let known = await environment.known()
        #expect(!known.isCurrent)
        #expect(!known.environment.isEmpty)
        _ = await environment.environment()
        #expect(try String(contentsOfFile: count, encoding: .utf8).split(separator: "\n").count == 2)
        #expect(await environment.known().isCurrent)
    }
}

extension Result where Failure == ShellEnvironment.CaptureFailure {
    var failure: Failure? {
        if case let .failure(failure) = self { return failure }
        return nil
    }
}
