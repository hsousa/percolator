import Foundation
import Testing
@testable import PercolatorSimWorkerKit

private final class RecordingTransport: HIDTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [HIDEvent] = []
    var events: [HIDEvent] { lock.withLock { recorded } }
    func submit(_ event: HIDEvent, ticket: HIDTicket, done: @escaping @Sendable (HIDError?) -> Void) {
        if ticket.claim() { lock.withLock { recorded.append(event) }; done(nil) }
    }
}

private struct RecordingProvider: HIDTransportProvider {
    let transport = RecordingTransport()
    func isHIDAvailable(_ frameworks: LoadedFrameworks?) -> Bool { true }
    func isRotationAvailable(_ frameworks: LoadedFrameworks?) -> Bool { true }
    func makeTransport(udid: String, developerDir: String) async throws -> any HIDTransport { transport }
}

private func touch(_ id: Int, _ phase: String, _ x: String, _ y: String) -> WorkerRequest {
    WorkerRequest(id: id, op: "touch", udid: "U", args: ["phase": phase, "x": x, "y": y])
}

@Suite(.timeLimit(.minutes(1))) struct FoldHIDTests {
    @Test func aSingleScreenDeviceKeepsTheTrackedRotationAndTargetZero() async {
        let provider = RecordingProvider()
        let table = WorkerOpTable(developerDir: "/dev", loader: { nil }).withHID(provider)
        #expect(await table.handle(touch(1, "down", "0.25", "0.75")).ok)
        #expect(provider.transport.events == [.touch(.down, x: 0.25, y: 0.75, pointer: 0)])
    }

    @Test func aTouchOnTheCoverScreenSendsTargetZero() async {
        let provider = RecordingProvider()
        let table = WorkerOpTable(developerDir: "/dev", loader: { nil }).withHID(provider)
        table.fold.update { $0.screens = [FoldCoreTests.cover, FoldCoreTests.inner]; $0.lit = FoldCoreTests.cover }
        #expect(await table.handle(touch(1, "down", "0.5", "0.5")).ok)
        #expect(provider.transport.events == [.touch(.down, x: 0.5, y: 0.5, pointer: 0)])
    }

    @Test func aTouchOnTheInnerScreenIsMappedThroughItsOrientationAndTargetsIt() async {
        let provider = RecordingProvider()
        let table = WorkerOpTable(developerDir: "/dev", loader: { nil }).withHID(provider)
        table.fold.update { $0.screens = [FoldCoreTests.cover, FoldCoreTests.inner]; $0.lit = FoldCoreTests.inner; $0.orientation = .landscapeRight }
        #expect(await table.handle(touch(1, "down", "0.25", "0.75")).ok)
        #expect(await table.handle(touch(2, "up", "0.25", "0.75")).ok)
        // landscapeRight: portrait (u, v) = (y, 1 - x)
        let expected: [HIDEvent] = [
            .screenTouch(.down, x: 0.75, y: 0.75, target: 3),
            .screenTouch(.up, x: 0.75, y: 0.75, target: 3),
        ]
        #expect(provider.transport.events == expected)
    }

    private static func foldableOnInner(_ table: WorkerOpTable) {
        table.fold.update { $0.screens = [FoldCoreTests.cover, FoldCoreTests.inner]; $0.lit = FoldCoreTests.inner; $0.orientation = .landscapeRight }
    }

    private static func switchToCover(_ table: WorkerOpTable) {
        table.fold.update { $0.lit = FoldCoreTests.cover; $0.orientation = .portrait }
    }

    @Test func anUpAfterTheLitScreenChangedStillLiftsTheHeldScreen() async {
        let provider = RecordingProvider()
        let table = WorkerOpTable(developerDir: "/dev", loader: { nil }).withHID(provider)
        Self.foldableOnInner(table)
        #expect(await table.handle(touch(1, "down", "0.25", "0.75")).ok)
        Self.switchToCover(table)
        #expect(await table.handle(touch(2, "up", "0.25", "0.75")).ok)
        let expected: [HIDEvent] = [
            .screenTouch(.down, x: 0.75, y: 0.75, target: 3),
            .screenTouch(.up, x: 0.75, y: 0.75, target: 3),
        ]
        #expect(provider.transport.events == expected)
    }

    @Test func aMoveAfterTheLitScreenChangedStaysOnTheHeldScreen() async {
        let provider = RecordingProvider()
        let table = WorkerOpTable(developerDir: "/dev", loader: { nil }).withHID(provider)
        Self.foldableOnInner(table)
        #expect(await table.handle(touch(1, "down", "0.25", "0.75")).ok)
        Self.switchToCover(table)
        #expect(await table.handle(touch(2, "move", "0.25", "0.75")).ok)
        #expect(provider.transport.events.last == .screenTouch(.move, x: 0.75, y: 0.75, target: 3))
    }

    @Test func aCancelAfterTheLitScreenChangedStillLiftsTheHeldScreen() async {
        let provider = RecordingProvider()
        let table = WorkerOpTable(developerDir: "/dev", loader: { nil }).withHID(provider)
        Self.foldableOnInner(table)
        #expect(await table.handle(touch(1, "down", "0.25", "0.75")).ok)
        Self.switchToCover(table)
        #expect(await table.handle(touch(2, "cancel", "0.25", "0.75")).ok)
        #expect(provider.transport.events.last == .screenTouch(.cancel, x: 0.75, y: 0.75, target: 3))
    }

    @Test func aNewDownAfterTheChangeUsesTheNewScreen() async {
        let provider = RecordingProvider()
        let table = WorkerOpTable(developerDir: "/dev", loader: { nil }).withHID(provider)
        Self.foldableOnInner(table)
        #expect(await table.handle(touch(1, "down", "0.25", "0.75")).ok)
        #expect(await table.handle(touch(2, "up", "0.25", "0.75")).ok)
        Self.switchToCover(table)
        #expect(await table.handle(touch(3, "down", "0.5", "0.5")).ok)
        #expect(provider.transport.events.last == .touch(.down, x: 0.5, y: 0.5, pointer: 0))
    }

    @Test func theDigitizerMessageCarriesTheTarget() {
        let plain = DigitizerWire.touch(.down, x: 0.5, y: 0.5)
        let inner = DigitizerWire.touch(.down, x: 0.5, y: 0.5, target: 3)
        guard case .map(let plainEnvelope) = plain, case .map(let innerEnvelope) = inner,
              case .map(let plainPayload)? = plainEnvelope["payload"], case .map(let innerPayload)? = innerEnvelope["payload"]
        else { Issue.record("shape"); return }
        #expect(plainPayload["target"] == .unsigned(0))
        #expect(innerPayload["target"] == .unsigned(3))
        #expect(DigitizerWire.message(for: .screenTouch(.move, x: 0.1, y: 0.2, target: 3)).count == 1)
    }

    @Test func aScreenTouchHasTheTouchDeadline() {
        let deadlines = HIDDeadlines.standard
        #expect(deadlines.timeout(for: .screenTouch(.down, x: 0, y: 0, target: 3)) == deadlines.touch)
    }

    private actor RotationRecorder {
        private(set) var sent: [DeviceOrientation] = []
        func record(_ orientation: DeviceOrientation) { sent.append(orientation) }
    }

    /// A foldable rotates through the guest vendor event, never the Purple orientation (the apps would not adapt).
    @Test func aFoldableRotatesThroughTheVendorEventNotThePurpleMessage() async {
        let provider = RecordingProvider()
        let table = WorkerOpTable(developerDir: "/dev", loader: { nil }).withHID(provider)
        Self.foldableOnInner(table)
        let recorder = RotationRecorder()
        table.fold.orientationSender = { _, orientation in await recorder.record(orientation) }
        let reply = await table.handle(WorkerRequest(id: 1, op: "rotate", udid: "U", args: ["direction": "right"]))
        #expect(reply.ok)
        #expect(await recorder.sent == [.landscapeRight])
        #expect(provider.transport.events.isEmpty)
        #expect(reply.result?["deviceDegrees"] == "90")
    }

    /// A closed cover's content never turns, so its picture follows the rotate we sent, from the cover's real pose.
    @Test func aRotateOnTheLitCoverTurnsFromItsPoseAndShowsTheNewPoseAtOnce() async {
        let provider = RecordingProvider()
        let table = WorkerOpTable(developerDir: "/dev", loader: { nil }).withHID(provider)
        table.fold.update { $0.screens = [FoldCoreTests.cover, FoldCoreTests.inner]; $0.lit = FoldCoreTests.cover
            $0.orientation = .portrait; $0.coverPose = .portraitUpsideDown }
        let recorder = RotationRecorder()
        table.fold.orientationSender = { _, orientation in await recorder.record(orientation) }
        let reply = await table.handle(WorkerRequest(id: 1, op: "rotate", udid: "U", args: ["direction": "right"]))
        #expect(await recorder.sent == [.landscapeLeft])   // upside down + a clockwise turn, not the stale tracked portrait + 1
        #expect(reply.result?["orientation"] == "landscapeLeft" && reply.result?["degrees"] == "270")
        #expect(table.fold.snapshot.coverPose == .landscapeLeft)
    }

    @Test func aFailedRotateOnTheCoverKeepsItsPose() async {
        let provider = RecordingProvider()
        let table = WorkerOpTable(developerDir: "/dev", loader: { nil }).withHID(provider)
        table.fold.update { $0.screens = [FoldCoreTests.cover, FoldCoreTests.inner]; $0.lit = FoldCoreTests.cover; $0.coverPose = .portrait }
        table.fold.orientationSender = { _, _ in throw HingeError("boom") }
        #expect(!(await table.handle(WorkerRequest(id: 1, op: "rotate", udid: "U", args: ["direction": "right"]))).ok)
        #expect(table.fold.snapshot.coverPose == .portrait)
    }

    @Test func aRotateOnTheInnerScreenNeverTouchesTheCoversPose() async {
        let provider = RecordingProvider()
        let table = WorkerOpTable(developerDir: "/dev", loader: { nil }).withHID(provider)
        Self.foldableOnInner(table)
        table.fold.update { $0.coverPose = .portrait }
        table.fold.orientationSender = { _, _ in }
        #expect((await table.handle(WorkerRequest(id: 1, op: "rotate", udid: "U", args: ["direction": "right"]))).ok)
        #expect(table.fold.snapshot.coverPose == .portrait)
    }

    @Test func aSingleScreenDeviceStillRotatesThroughThePurpleMessage() async {
        let provider = RecordingProvider()
        let table = WorkerOpTable(developerDir: "/dev", loader: { nil }).withHID(provider)
        let recorder = RotationRecorder()
        table.fold.orientationSender = { _, orientation in await recorder.record(orientation) }
        #expect(await table.handle(WorkerRequest(id: 1, op: "rotate", udid: "U", args: ["direction": "right"])).ok)
        #expect(provider.transport.events == [.orientation(.landscapeRight)])
        #expect(await recorder.sent.isEmpty)
    }

    @Test func aFailedFoldableRotateLeavesTheTrackedRotationAndReplies() async {
        let provider = RecordingProvider()
        let table = WorkerOpTable(developerDir: "/dev", loader: { nil }).withHID(provider)
        Self.foldableOnInner(table)
        table.fold.orientationSender = { _, _ in throw HingeError("boom") }
        let reply = await table.handle(WorkerRequest(id: 1, op: "rotate", udid: "U", args: ["direction": "right"]))
        #expect(!reply.ok && reply.message?.contains("boom") == true)
        #expect(table.orientation.value == .portrait)
    }
}
