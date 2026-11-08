import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// Simctl whose every call parks until `release(udid)`; records the peak concurrency per udid.
private final class GatedSimctl: SimctlRunning, @unchecked Sendable {
    private let lock = NSLock()
    private var parked: [String: [CheckedContinuation<Void, Never>]] = [:]
    private var running: [String: Int] = [:]
    private var peak: [String: Int] = [:]
    private var order: [String] = []
    private var failNext = false

    var maxConcurrent: [String: Int] { lock.withLock { peak } }
    var started: [String] { lock.withLock { order } }
    func failFirstCall() { lock.withLock { failNext = true } }

    func parkedCount(_ udid: String) -> Int { lock.withLock { parked[udid]?.count ?? 0 } }

    func release(_ udid: String) {
        let next = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            guard var queue = parked[udid], !queue.isEmpty else { return nil }
            let first = queue.removeFirst()
            parked[udid] = queue
            return first
        }
        next?.resume()
    }

    func run(_ arguments: [String]) async throws -> Data {
        let udid = arguments[1]
        let shouldFail = lock.withLock { () -> Bool in
            running[udid, default: 0] += 1
            peak[udid] = max(peak[udid] ?? 0, running[udid] ?? 0)
            order.append(arguments.last ?? "")
            defer { failNext = false }
            return failNext
        }
        defer { lock.withLock { running[udid, default: 1] -= 1 } }
        if shouldFail { throw SimctlError.failed(status: 1, message: "boom") }
        await withCheckedContinuation { continuation in lock.withLock { parked[udid, default: []].append(continuation) } }
        return Data()
    }
}

@Suite(.timeLimit(.minutes(1))) struct SimulatorControlServiceTests {
    private let session = SessionID(host: HostID(rawValue: "h"), local: "s")

    private func params(_ setting: SimulatorSetting, _ value: String, udid: String = "A1") -> SimulatorControlParams {
        SimulatorControlParams(sessionID: session, udid: udid, setting: setting, value: value)
    }

    @Test func negativeLatitudeIsPassedWithoutADoubleDash() async throws {
        let simctl = FakeSimctl(responses: [Data()])
        let service = SimulatorControlService(simctl: simctl, workers: { _ in nil }, validator: SimulatorProvider.validateLoose)
        try await service.apply(params(.locationSet, "-12.5,3"))
        #expect(simctl.calls == [["location", "A1", "set", "-12.500000,3.000000"]])
    }

    @Test func publicSettingsGoThroughSimctl() async throws {
        let simctl = FakeSimctl(responses: [Data(), Data(), Data(), Data(), Data()])
        let service = SimulatorControlService(simctl: simctl, workers: { _ in nil }, validator: SimulatorProvider.validateLoose)
        try await service.apply(params(.appearance, "dark"))
        try await service.apply(params(.contentSize, "accessibility-large"))
        try await service.apply(params(.increaseContrast, "on"))
        try await service.apply(params(.locationSet, "37.77,-122.42"))
        try await service.apply(params(.locationClear, ""))
        #expect(simctl.calls == [
            ["ui", "A1", "appearance", "dark"],
            ["ui", "A1", "content_size", "accessibility-large"],
            ["ui", "A1", "increase_contrast", "enabled"],
            ["location", "A1", "set", "37.770000,-122.420000"],
            ["location", "A1", "clear"],
        ])
    }

    @Test func locationIsRebuiltFromTheParsedNumbers() async throws {
        let simctl = FakeSimctl(responses: [Data(), Data(), Data(), Data()])
        let service = SimulatorControlService(simctl: simctl, workers: { _ in nil }, validator: SimulatorProvider.validateLoose)
        for value in ["1e1,2E0", "0x1p3,-0x1p2", "-33.8688,151.2093", "+5,.5"] {
            try await service.apply(params(.locationSet, value))
        }
        #expect(simctl.calls.map(\.last) == ["10.000000,2.000000", "8.000000,-4.000000", "-33.868800,151.209300", "5.000000,0.500000"])
    }

    @Test func increaseContrastOffMapsToDisabled() async throws {
        let simctl = FakeSimctl(responses: [Data()])
        let service = SimulatorControlService(simctl: simctl, workers: { _ in nil }, validator: SimulatorProvider.validateLoose)
        try await service.apply(params(.increaseContrast, "off"))
        #expect(simctl.calls == [["ui", "A1", "increase_contrast", "disabled"]])
    }

    @Test func accessibilitySettingsGoToTheWorker() async throws {
        let worker = StubWorker()
        let simctl = FakeSimctl(responses: [])
        let service = SimulatorControlService(simctl: simctl, workers: { _ in worker }, validator: SimulatorProvider.validateLoose)
        try await service.apply(params(.reduceMotion, "on"))
        #expect(await worker.requests.map(\.op) == ["axSet"])
        #expect(await worker.requests.first?.args == ["key": "reduceMotion", "value": "on"])
        #expect(simctl.calls.isEmpty)
    }

    @Test func accessibilityWithoutAWorkerIsUnavailable() async {
        let service = SimulatorControlService(simctl: FakeSimctl(responses: []), workers: { _ in nil }, validator: SimulatorProvider.validateLoose)
        await #expect(throws: ProtocolError.self) { try await service.apply(params(.voiceOver, "on")) }
    }

    @Test func rejectsBadValuesBeforeTouchingAnything() async {
        let simctl = FakeSimctl(responses: [])
        let worker = StubWorker()
        let service = SimulatorControlService(simctl: simctl, workers: { _ in worker }, validator: SimulatorProvider.validateLoose)
        let bad: [(SimulatorSetting, String)] = [
            (.appearance, "sepia"), (.locationSet, "north"), (.locationSet, "91,0"), (.locationSet, "0,181"),
            (.locationSet, "nan,0"), (.locationSet, "1,2,3"), (.increaseContrast, "maybe"),
            (.contentSize, ""), (.contentSize, "large;rm"), (.contentSize, "--help"), (.contentSize, "extra large"),
            (.contentSize, "größe"), (.contentSize, "x1"),
            (.reduceMotion, "maybe"), (.colorFilter, "sepia"), (.liquidGlass, "frosted"),
        ]
        for (setting, value) in bad {
            await #expect(throws: ProtocolError.self, "\(setting) \(value)") { try await service.apply(params(setting, value)) }
        }
        #expect(simctl.calls.isEmpty)
        #expect(await worker.requests.isEmpty)
    }

    @Test func rejectsBadUDID() async {
        let simctl = FakeSimctl(responses: [])
        let service = SimulatorControlService(simctl: simctl, workers: { _ in nil }, validator: SimulatorProvider.validateLoose)
        do {
            try await service.apply(params(.appearance, "dark", udid: "../x"))
            Issue.record("expected a throw")
        } catch let error as ProtocolError {
            #expect(error.code == .invalidRequest)
        } catch { Issue.record("unexpected \(error)") }
        #expect(simctl.calls.isEmpty)
    }

    @Test func simctlFailureSurfacesAsUnavailable() async {
        let simctl = FakeSimctl(failures: [SimctlError.failed(status: 1, message: "no such device")])
        let service = SimulatorControlService(simctl: simctl, workers: { _ in nil }, validator: SimulatorProvider.validateLoose)
        do {
            try await service.apply(params(.appearance, "dark"))
            Issue.record("expected throw")
        } catch let error as ProtocolError {
            #expect(error.code == .simulatorUnavailable)
            #expect(error.message == "no such device")
        } catch { Issue.record("unexpected \(error)") }
    }

    @Test(.timeLimit(.minutes(1))) func sameUDIDNeverOverlapsAndRunsFIFO() async throws {
        let simctl = GatedSimctl()
        let service = SimulatorControlService(simctl: simctl, workers: { _ in nil }, validator: SimulatorProvider.validateLoose)
        let values = ["light", "dark", "light", "dark", "light"]
        var tasks: [Task<Void, Error>] = []
        for (index, value) in values.enumerated() {
            tasks.append(Task { try await service.apply(params(.appearance, value)) })
            // Submit strictly in order: the first parks in simctl, each later one queues behind it.
            if index == 0 {
                while simctl.parkedCount("A1") < 1 { await Task.yield() }
            } else {
                while await service.queuedCount("A1") < index { await Task.yield() }
            }
        }
        for index in 0..<values.count {
            while simctl.parkedCount("A1") < 1 { await Task.yield() }
            #expect(simctl.started.count == index + 1)
            simctl.release("A1")
            // The next waiter only starts after the current call has returned and released.
            if index + 1 < values.count { while simctl.started.count < index + 2 { await Task.yield() } }
        }
        for task in tasks { try await task.value }
        #expect(simctl.maxConcurrent["A1"] == 1)
        #expect(simctl.started == values)
        #expect(await service.queuedCount("A1") == 0)
    }

    @Test(.timeLimit(.minutes(1))) func differentUDIDsAreNotBlocked() async throws {
        let simctl = GatedSimctl()
        let service = SimulatorControlService(simctl: simctl, workers: { _ in nil }, validator: SimulatorProvider.validateLoose)
        let first = Task { try await service.apply(params(.appearance, "dark", udid: "A1")) }
        let second = Task { try await service.apply(params(.appearance, "dark", udid: "B2")) }
        while simctl.parkedCount("A1") < 1 || simctl.parkedCount("B2") < 1 { await Task.yield() }
        simctl.release("A1")
        simctl.release("B2")
        try await first.value
        try await second.value
    }

    @Test(.timeLimit(.minutes(1))) func aThrowingApplyReleasesTheDevice() async throws {
        let simctl = GatedSimctl()
        simctl.failFirstCall()
        let service = SimulatorControlService(simctl: simctl, workers: { _ in nil }, validator: SimulatorProvider.validateLoose)
        await #expect(throws: ProtocolError.self) { try await service.apply(params(.appearance, "dark")) }
        let next = Task { try await service.apply(params(.appearance, "light")) }
        while simctl.parkedCount("A1") < 1 { await Task.yield() }
        simctl.release("A1")
        try await next.value
    }

    @Test(.timeLimit(.minutes(1))) func aCancelledQueuedCallerNeverRunsItsCommand() async throws {
        let simctl = GatedSimctl()
        let service = SimulatorControlService(simctl: simctl, workers: { _ in nil }, validator: SimulatorProvider.validateLoose)
        let first = Task { try await service.apply(params(.appearance, "dark")) }
        while simctl.parkedCount("A1") < 1 { await Task.yield() }
        let second = Task { try await service.apply(params(.appearance, "light")) }
        while await service.queuedCount("A1") < 1 { await Task.yield() }
        second.cancel()
        simctl.release("A1")
        try await first.value
        for _ in 0..<500 { await Task.yield() }
        #expect(simctl.started == ["dark"])
        simctl.release("A1") // unparks the cancelled caller's command if it wrongly ran
        let result = await second.result
        #expect(throws: CancellationError.self) { try result.get() }
        #expect(simctl.started == ["dark"])
        #expect(await service.queuedCount("A1") == 0)
    }
}
