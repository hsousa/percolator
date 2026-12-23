import Foundation
import PercolatorProtocol

/// An iPad simulator's own pointer (`simulator.pointer`, #1544). One hold owns it at a time: a later `begin` takes it
/// over. The guest keeps the pointer and its held buttons as long as the worker has it, so every way the owner can go (its
/// end, a failed event, release, a lost connection) sends the worker an `end`; a worker that stops takes it along.
extension SimulatorService {
    func pointer(_ params: SimulatorPointerParams, connection: UUID = SimulatorService.noConnection) async throws {
        let udid = params.udid
        let worker = try heldWorker(udid, connection: connection, refusal: "Attach the simulator before sending input")
        let hold = HoldKey(connection: connection, session: params.sessionID)
        do { try Self.validate(params.events) } catch {
            // Every refusal ends the sender's pointer: its client takes it as gone and sends no `end`.
            endPointer(udid: udid) { $0 == hold }
            throw error
        }
        guard let last = params.events.last else { return }
        if params.events.contains(where: { $0.kind == .begin }) {
            pointerOwners[udid] = hold
        } else if pointerOwners[udid] != hold {
            // The late `end` of a tab whose pointer was taken over: the new owner's stays.
            if last.kind == .end { return }
            throw ProtocolError(code: .simulatorUnavailable, message: "Another tab is using the simulator's pointer")
        }
        if last.kind == .end { pointerOwners[udid] = nil }
        let previous = inputTail[udid]
        let events = params.events
        // Behind every touch and pointer batch already queued for the device.
        let task = Task<Void, any Error> {
            _ = await previous?.result
            do {
                for event in events { try await Self.sendPointer(event, to: worker) }
            } catch {
                try? await Self.sendPointer(.end, to: worker)
                throw error
            }
        }
        inputTail[udid] = task
        do { try await task.value } catch {
            if pointerOwners[udid] == hold { pointerOwners[udid] = nil }
            throw error
        }
    }

    /// The owner matching `matches` is going: its pointer ends behind the input already queued. Call while the worker is
    /// still registered as attached.
    func endPointer(udid: String, where matches: (HoldKey) -> Bool) {
        guard let owner = pointerOwners[udid], matches(owner) else { return }
        pointerOwners[udid] = nil
        guard let worker = try? heldWorker(udid, connection: nil, refusal: "") else { return }
        let previous = inputTail[udid]
        inputTail[udid] = Task {
            _ = await previous?.result
            try await Self.sendPointer(.end, to: worker)
        }
    }

    private static func sendPointer(_ event: SimulatorPointerEvent, to worker: any SimWorking) async throws {
        var args = ["kind": event.kind.rawValue]
        if let x = event.x { args["x"] = String(format: "%.6f", x) }
        if let y = event.y { args["y"] = String(format: "%.6f", y) }
        if let dx = event.dx { args["dx"] = String(format: "%.3f", dx) }
        if let dy = event.dy { args["dy"] = String(format: "%.3f", dy) }
        if let phase = event.phase { args["phase"] = phase.rawValue }
        if let buttons = event.buttons { args["buttons"] = String(buttons) }
        let reply = try await worker.send(SimWorkerRequest(op: "pointer", args: args))
        guard reply.ok else { throw ProtocolError(code: .simulatorUnavailable, message: reply.message ?? "Pointer input failed") }
    }

    static func validate(_ events: [SimulatorPointerEvent]) throws {
        guard events.count <= maxEventsPerBatch else {
            throw ProtocolError(code: .invalidRequest, message: "Too many pointer events in one batch")
        }
        for event in events {
            let valid = switch event.kind {
            case .begin, .end: true
            case .move: [event.x, event.y].allSatisfy { $0.map { (0...1).contains($0) } ?? false }
            case .scroll: [event.dx, event.dy].allSatisfy { $0.map { abs($0) <= SimulatorPointerEvent.maxDelta } ?? false }
            case .buttons: event.buttons.map { (0...3).contains($0) } ?? false
            }
            guard valid else { throw ProtocolError(code: .invalidRequest, message: "Invalid pointer event") }
        }
    }
}
