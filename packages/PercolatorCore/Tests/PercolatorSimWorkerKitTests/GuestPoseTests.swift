import Foundation
import Testing
@testable import PercolatorSimWorkerKit

/// Real lines from a Duo's guest log (iOS 27.1).
private enum Lines {
    static let coverLandscapeLeft = "2026-11-07 19:32:29.997 Df SpringBoard[83464:11fb105e] [com.apple.locationd.Motion:DeviceState] Sending MagicPose event to client: CMMagicPoseEvent deviceOrientation:LandscapeLeft deviceOrientation0:LandscapeLeft deviceOrientation1:Ambiguous hingeState:Closed tabletopPose:Ambiguous stableOrientationState:Ambiguous timestamp: 436764.863820"
    static let unfolded = "2026-11-07 19:41:36.386 Df SpringBoard[83464:1208945b] [com.apple.locationd.Motion:DeviceState] Sending MagicPose event to client: CMMagicPoseEvent deviceOrientation:LandscapeRight deviceOrientation0:LandscapeLeft deviceOrientation1:LandscapeRight hingeState:OpenFlat tabletopPose:Ambiguous stableOrientationState:Ambiguous timestamp: 437311.252086"
    static let upsideDown = "2026-11-07 19:36:09.205 Df SpringBoard[83464:1202425f] [com.apple.locationd.Motion:DeviceState] Sending MagicPose event to client: CMMagicPoseEvent deviceOrientation:PortraitUpsideDown deviceOrientation0:PortraitUpsideDown deviceOrientation1:Ambiguous hingeState:Closed tabletopPose:Ambiguous stableOrientationState:Ambiguous timestamp: 436984.071406"
    static let portrait = "2026-11-07 19:33:15.136 Df SpringBoard[83464:11fe6a9a] [com.apple.locationd.Motion:DeviceState] Sending MagicPose event to client: CMMagicPoseEvent deviceOrientation:Portrait deviceOrientation0:Portrait deviceOrientation1:Ambiguous hingeState:Closed tabletopPose:Ambiguous stableOrientationState:Ambiguous timestamp: 436810.001730"
    static let surfaceChanged = "2026-11-07 19:32:29.997 Df SpringBoard[83464:11fb105e] [com.apple.SpringBoard:DevicePose] CMMagicPose surface orientation changed: cover Pu -> Ll, inner Am -> Am"
    static let header = "Timestamp               Ty Process[PID:TID]"
}

@Suite(.timeLimit(.minutes(1))) struct GuestPoseTests {
    @Test func aClosedLineGivesTheCoverAndNoInner() {
        #expect(GuestPoseLog.parse(Lines.coverLandscapeLeft) == GuestPose(cover: .landscapeLeft, inner: nil, main: .landscapeLeft))
        #expect(GuestPoseLog.parse(Lines.upsideDown) == GuestPose(cover: .portraitUpsideDown, inner: nil, main: .portraitUpsideDown))
        #expect(GuestPoseLog.parse(Lines.portrait) == GuestPose(cover: .portrait, inner: nil, main: .portrait))
    }

    @Test func anUnfoldedLineGivesBothScreensSeparately() {
        #expect(GuestPoseLog.parse(Lines.unfolded) == GuestPose(cover: .landscapeLeft, inner: .landscapeRight, main: .landscapeRight))
    }

    @Test func theMainFieldIsParsedWithoutTheScreenFields() {
        // A plain phone has no cover/inner: only the main device orientation can be on the line (unverified live: #350 probe).
        let line = "Sending MagicPose event to client: CMMagicPoseEvent deviceOrientation:LandscapeLeft hingeState:Closed"
        #expect(GuestPoseLog.parse(line) == GuestPose(cover: nil, inner: nil, main: .landscapeLeft))
        let ambiguous = "Sending MagicPose event to client: CMMagicPoseEvent deviceOrientation:Ambiguous hingeState:Closed"
        #expect(GuestPoseLog.parse(ambiguous) == GuestPose(cover: nil, inner: nil, main: nil))
    }

    @Test func theMainKeyDoesNotMatchTheNumberedKeys() {
        let line = "Sending MagicPose event to client: CMMagicPoseEvent deviceOrientation0:Portrait deviceOrientation1:LandscapeRight"
        #expect(GuestPoseLog.parse(line) == GuestPose(cover: .portrait, inner: .landscapeRight, main: nil))
    }

    @Test func otherLinesAreNotPoses() {
        #expect(GuestPoseLog.parse(Lines.surfaceChanged) == nil)
        #expect(GuestPoseLog.parse(Lines.header) == nil)
        #expect(GuestPoseLog.parse("") == nil)
        #expect(GuestPoseLog.parse("Sending MagicPose event to client: garbage") == nil)
    }

    @Test func anUnknownOrientationNameIsAmbiguous() {
        let line = "Sending MagicPose event to client: CMMagicPoseEvent deviceOrientation0:FaceUp deviceOrientation1:Portrait"
        #expect(GuestPoseLog.parse(line) == GuestPose(cover: nil, inner: .portrait))
    }

    @Test func theNewestLineWins() {
        let output = [Lines.header, Lines.coverLandscapeLeft, Lines.surfaceChanged, Lines.upsideDown, Lines.portrait, Lines.surfaceChanged]
            .joined(separator: "\n")
        #expect(GuestPoseLog.latest(in: output)?.cover == .portrait)
        #expect(GuestPoseLog.latest(in: Lines.header + "\n") == nil)
        #expect(GuestPoseLog.latest(in: "") == nil)
    }

    // MARK: reader

    private final class Runner: CommandRunning, @unchecked Sendable {
        private let lock = NSLock()
        private var replies: [Result<CommandResult, any Error>]
        private(set) var calls: [(exe: String, args: [String])] = []

        init(_ replies: [Result<CommandResult, any Error>]) { self.replies = replies }

        func run(_ executable: String, _ args: [String], timeout: Duration) async throws -> CommandResult {
            let next: Result<CommandResult, any Error> = lock.withLock {
                calls.append((executable, args))
                return replies.isEmpty ? .success(CommandResult(status: 0, stdout: "", stderr: "")) : replies.removeFirst()
            }
            return try next.get()
        }
    }

    private static let udid = "21D43D84-E30D-4192-8E88-33494D68E70F"

    private static func ok(_ output: String) -> Result<CommandResult, any Error> {
        .success(CommandResult(status: 0, stdout: output, stderr: ""))
    }

    @Test func theReaderAsksTheGuestLogFirstFor10MinutesThenFor20Seconds() async {
        let runner = Runner([Self.ok(Lines.portrait), Self.ok(Lines.upsideDown)])
        let reader = GuestLogPoseReader(udid: Self.udid, runner: runner)
        #expect(await reader.latest()?.cover == .portrait)
        #expect(await reader.latest()?.cover == .portraitUpsideDown)
        #expect(runner.calls.map(\.exe) == ["/usr/bin/xcrun", "/usr/bin/xcrun"])
        #expect(runner.calls[0].args == ["simctl", "spawn", Self.udid, "log", "show", "--last", "10m", "--style", "compact",
                                         "--predicate", "eventMessage CONTAINS \"Sending MagicPose event\""])
        #expect(runner.calls[1].args[6] == "20s")
    }

    @Test func aFailedReadKeepsTheWideWindowForTheNextOne() async {
        struct Boom: Error {}
        let runner = Runner([.failure(Boom()), .success(CommandResult(status: 1, stdout: Lines.portrait, stderr: "")), Self.ok(Lines.portrait)])
        let reader = GuestLogPoseReader(udid: Self.udid, runner: runner)
        #expect(await reader.latest() == nil)      // throws
        #expect(await reader.latest() == nil)      // non-zero exit: output not trusted
        #expect(await reader.latest()?.cover == .portrait)
        #expect(runner.calls.map { $0.args[6] } == ["10m", "10m", "10m"])
    }

    @Test func aReadWithNoPoseLineIsNilNotAnError() async {
        let reader = GuestLogPoseReader(udid: Self.udid, runner: Runner([Self.ok(Lines.header)]))
        #expect(await reader.latest() == nil)
    }

    @Test func anInvalidUDIDNeverSpawnsAnything() async {
        let runner = Runner([])
        let reader = GuestLogPoseReader(udid: "not-a-uuid; rm -rf", runner: runner)
        #expect(await reader.latest() == nil)
        #expect(runner.calls.isEmpty)
    }
}
