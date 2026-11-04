import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct SimWorkerClientTests {
    @Test func helloReturnsCapabilities() async throws {
        let worker = try FakeSimWorker(capabilities: ["ax", "touch"])
        let client = SimWorkerClient(executable: worker.executable, udid: "A1")
        let caps = try await client.capabilities()
        #expect(caps == ["ax", "touch"])
        await client.stop()
    }

    @Test func axSetRoundTrips() async throws {
        let worker = try FakeSimWorker(capabilities: ["ax"])
        let client = SimWorkerClient(executable: worker.executable, udid: "A1")
        let reply = try await client.send(SimWorkerRequest(op: "axSet", args: ["key": "reduceMotion", "value": "on"]))
        #expect(reply.ok)
        #expect(worker.log().contains("axSet reduceMotion on"))
        #expect(worker.log().contains("launch A1"))
        await client.stop()
    }

    @Test func crashRestartsOnceThenFuses() async throws {
        let worker = try FakeSimWorker(capabilities: ["ax"], crashOnOp: "crash")
        let client = SimWorkerClient(executable: worker.executable, udid: "A1", restartDelay: .milliseconds(10))
        _ = try await client.capabilities()
        _ = try? await client.send(SimWorkerRequest(op: "crash", args: [:]))
        #expect(await client.status == .restarting)
        _ = try await client.capabilities()
        #expect(worker.launchCount == 2)
        _ = try? await client.send(SimWorkerRequest(op: "crash", args: [:]))
        await #expect(throws: ProtocolError.self) { _ = try await client.capabilities() }
        #expect(await client.status == .fused)
        await client.stop()
        #expect(await client.status == .fused)
    }

    @Test func crashMidRequestFailsItWithUnavailable() async throws {
        let worker = try FakeSimWorker(capabilities: [], crashOnOp: "crash")
        let client = SimWorkerClient(executable: worker.executable, udid: "A1", restartDelay: .milliseconds(10))
        do {
            _ = try await client.send(SimWorkerRequest(op: "crash", args: [:]))
            Issue.record("expected a throw")
        } catch let error as ProtocolError {
            #expect(error.code == .simulatorUnavailable)
            #expect(error.message.contains("crashed") || error.message.contains("write failed"))
        }
        await client.stop()
    }

    @Test func recoverClearsTheFuse() async throws {
        let worker = try FakeSimWorker(capabilities: ["ax"], crashOnOp: "crash")
        let client = SimWorkerClient(executable: worker.executable, udid: "A1", restartDelay: .milliseconds(5))
        _ = try? await client.send(SimWorkerRequest(op: "crash", args: [:]))
        _ = try? await client.send(SimWorkerRequest(op: "crash", args: [:]))
        #expect(await client.status == .fused)
        await #expect(throws: ProtocolError.self) { _ = try await client.capabilities() }
        await client.recover()
        #expect(await client.status == .stopped)
        #expect(try await client.capabilities() == ["ax"])
        await client.stop()
    }

    @Test func healthyUptimeResetsTheRestartBudget() async throws {
        let worker = try FakeSimWorker(capabilities: ["ax"], crashOnOp: "crash")
        let client = SimWorkerClient(executable: worker.executable, udid: "A1", restartDelay: .milliseconds(5),
                                     healthyUptime: .milliseconds(50))
        _ = try? await client.send(SimWorkerRequest(op: "crash", args: [:]))
        _ = try await client.capabilities()
        try await Task.sleep(for: .milliseconds(400))
        _ = try? await client.send(SimWorkerRequest(op: "crash", args: [:]))
        #expect(await client.status == .restarting)
        await client.stop()
    }

    @Test func stopFailsInFlightRequestAndIsIdempotent() async throws {
        let worker = try FakeSimWorker(capabilities: [], hangOnOp: "hang")
        let client = SimWorkerClient(executable: worker.executable, udid: "A1")
        _ = try await client.capabilities()
        let inFlight = Task { try await client.send(SimWorkerRequest(op: "hang", args: [:])) }
        await worker.waitForLog(containing: "recv hang")
        await client.stop()
        await client.stop()
        await #expect(throws: ProtocolError.self) { _ = try await inFlight.value }
        #expect(await client.status == .stopped)
    }

    @Test func stopTerminatesTheChild() async throws {
        let worker = try FakeSimWorker(capabilities: [])
        let client = SimWorkerClient(executable: worker.executable, udid: "A1")
        _ = try await client.capabilities()
        await client.stop()
        #expect(await client.status == .stopped)
    }

    @Test func sendAfterStopThrowsAndSpawnsNothing() async throws {
        let worker = try FakeSimWorker(capabilities: [])
        let client = SimWorkerClient(executable: worker.executable, udid: "A1")
        await client.stop()
        await #expect(throws: ProtocolError.self) { _ = try await client.send(SimWorkerRequest(op: "hello", args: [:])) }
        await #expect(throws: ProtocolError.self) { _ = try await client.capabilities() }
        await client.recover()
        await #expect(throws: ProtocolError.self) { _ = try await client.capabilities() }
        #expect(worker.launchCount == 0)
    }

    @Test func aSendWaitingOutTheRestartDelayDoesNotRelaunchAfterStop() async throws {
        let worker = try FakeSimWorker(capabilities: [], crashOnOp: "crash")
        let client = SimWorkerClient(executable: worker.executable, udid: "A1", restartDelay: .seconds(5))
        _ = try? await client.send(SimWorkerRequest(op: "crash", args: [:]))
        #expect(await client.status == .restarting)
        let waiting = Task { try await client.send(SimWorkerRequest(op: "hello", args: [:])) }
        for _ in 0..<20 { await Task.yield() }
        await client.stop()
        do {
            _ = try await waiting.value
            Issue.record("expected a throw")
        } catch let error as ProtocolError {
            #expect(error.code == .simulatorUnavailable)
        }
        #expect(worker.launchCount == 1)
        #expect(await client.status == .stopped)
    }
}
