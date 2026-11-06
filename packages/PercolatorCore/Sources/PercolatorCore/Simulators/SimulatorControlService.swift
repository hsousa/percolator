import Foundation
import PercolatorProtocol

/// Routes each typed setting to `simctl` (public) or the worker (accessibility helper). Never raw shell.
/// Values are validated before anything is queued or run. Calls for one udid run strictly one at a time, FIFO.
actor SimulatorControlService {
    private enum Action {
        case simctl([String])
        case worker(SimWorkerRequest)
    }

    private let simctl: any SimctlRunning
    private let workers: @Sendable (String) -> (any SimWorking)?
    /// udids whose turn is held. Ownership is handed straight to the first waiter on release (never cleared in
    /// between), so a newcomer arriving across a suspension can't barge ahead and no wakeup can be lost.
    private var busy: Set<String> = []
    private var waiters: [String: [CheckedContinuation<Void, Never>]] = [:]

    private let validator: SimulatorIDValidator

    init(simctl: any SimctlRunning, workers: @escaping @Sendable (String) -> (any SimWorking)?,
         validator: @escaping SimulatorIDValidator = SimulatorProvider.validateUUID) {
        self.simctl = simctl
        self.workers = workers
        self.validator = validator
    }

    func apply(_ params: SimulatorControlParams) async throws {
        try validator(params.udid)
        let action = try Self.plan(params)
        await acquire(params.udid)
        defer { release(params.udid) }
        // A caller cancelled while queued still gets the turn handed to it (the wait can't be cancelled); it must not run.
        try Task.checkCancellation()
        switch action {
        case .simctl(let arguments):
            _ = try await run(arguments)
        case .worker(let request):
            try await send(request, udid: params.udid)
        }
    }

    /// Callers waiting behind the running call for `udid` (test seam).
    func queuedCount(_ udid: String) -> Int { waiters[udid]?.count ?? 0 }

    private static func plan(_ params: SimulatorControlParams) throws -> Action {
        let udid = params.udid, value = params.value
        switch params.setting {
        case .appearance:
            guard ["light", "dark"].contains(value) else { throw bad("appearance") }
            return .simctl(["ui", udid, "appearance", value])
        case .contentSize:
            // Category names or increment/decrement: ASCII letters and "-" only, starting with a letter (no flags).
            guard let first = value.first, first.isASCII, first.isLetter,
                  value.allSatisfy({ ($0.isASCII && $0.isLetter) || $0 == "-" }) else { throw bad("text size") }
            return .simctl(["ui", udid, "content_size", value])
        case .increaseContrast:
            return .simctl(["ui", udid, "increase_contrast", try enabled(value)])
        case .locationSet:
            guard let location = Self.location(value) else { throw bad("location") }
            return .simctl(["location", udid, "set", location])
        case .locationClear:
            return .simctl(["location", udid, "clear"])
        case .reduceMotion, .reduceTransparency, .buttonShapes, .voiceOver:
            _ = try enabled(value)
            return .worker(axRequest(params))
        case .colorFilter:
            guard ["none", "grayscale", "protanopia", "deuteranopia", "tritanopia"].contains(value) else {
                throw bad("color filter")
            }
            return .worker(axRequest(params))
        case .liquidGlass:
            guard ["clear", "tinted"].contains(value) else { throw bad("Liquid Glass") }
            return .worker(axRequest(params))
        }
    }

    private static func axRequest(_ params: SimulatorControlParams) -> SimWorkerRequest {
        SimWorkerRequest(op: "axSet", args: ["key": params.setting.rawValue, "value": params.value])
    }

    private func send(_ request: SimWorkerRequest, udid: String) async throws {
        guard let worker = workers(udid) else {
            throw ProtocolError(code: .simulatorUnavailable, message: "This control needs the simulator worker and the Xcode iOS Simulator SDK")
        }
        let reply = try await worker.send(request)
        guard reply.ok else {
            throw ProtocolError(code: .simulatorUnavailable, message: reply.message ?? "The simulator worker refused the setting")
        }
    }

    private func run(_ arguments: [String]) async throws -> Data {
        do { return try await simctl.run(arguments) } catch let error as SimctlError {
            if case .failed(_, let message) = error { throw ProtocolError(code: .simulatorUnavailable, message: message) }
            if case .outputTooLarge = error { throw ProtocolError(code: .simulatorUnavailable, message: "simctl output was too large") }
            throw ProtocolError(code: .simulatorUnavailable, message: "simctl isn't available")
        }
    }

    private static func enabled(_ value: String) throws -> String {
        switch value {
        case "on": "enabled"
        case "off": "disabled"
        default: throw bad("toggle")
        }
    }

    /// `"lat,lon"` (|lat| ≤ 90, |lon| ≤ 180) rebuilt as `%.6f,%.6f` from the parsed numbers, so exponent/hex forms
    /// (`1e1`, `0x1p3`) never reach simctl; nil when invalid. Also what `SimulatorService` records as the location.
    static func location(_ value: String) -> String? {
        let parts = value.split(separator: ",", omittingEmptySubsequences: false).map { Double($0) }
        guard parts.count == 2, let lat = parts[0], let lon = parts[1], abs(lat) <= 90, abs(lon) <= 180 else { return nil }
        return String(format: "%.6f,%.6f", lat, lon)
    }

    private static func bad(_ what: String) -> ProtocolError {
        ProtocolError(code: .invalidRequest, message: "Invalid \(what) value")
    }

    private func acquire(_ udid: String) async {
        if busy.insert(udid).inserted { return }
        // Resumed by `release` with ownership already transferred to us.
        await withCheckedContinuation { waiters[udid, default: []].append($0) }
    }

    private func release(_ udid: String) {
        guard var queue = waiters[udid], !queue.isEmpty else {
            busy.remove(udid)
            waiters[udid] = nil
            return
        }
        let next = queue.removeFirst()
        waiters[udid] = queue.isEmpty ? nil : queue
        next.resume()
    }
}
