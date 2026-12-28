import Foundation
import PercolatorProtocol

/// The agent-tool ops (#291): `simulator.uiTree`, `simulator.text` (worker, holder rules as `input`) and `simulator.app`
/// (`simctl launch|terminate|openurl`, booted device).
extension SimulatorService {
    /// `text` limits; the worker enforces the same (`TextOpArgs`), refused here first so nothing invalid is queued.
    static let maxTextCharacters = 1000
    static let maxTextKeys = 100
    /// Key names `text`'s `keys` accept (the worker's `KeyboardKey` allow-list).
    static let textKeys: Set<String> = ["return", "delete", "tab", "escape", "space", "left", "right", "up", "down"]
    static let maxBundleIDLength = 255
    static let maxURLLength = 2048

    /// `simulator.uiTree`: worker `uiTree {}` → the frontmost app's elements (normalised 0–1, displayed orientation).
    func uiTree(_ params: SimulatorDeviceParams, connection: UUID?) async throws -> SimulatorUITree {
        let reply = try await agentOp(params.udid, connection: connection, capability: "accessibility",
                                      missing: "The simulator's accessibility tree isn't available",
                                      SimWorkerRequest(op: "uiTree", args: [:]))
        return try Self.uiTree(from: reply.result ?? [:])
    }

    /// `simulator.text`: worker `text {text, keys?}` (text typed first, then the keys).
    func text(_ params: SimulatorTextParams, connection: UUID?) async throws {
        let keys = params.keys ?? []
        try Self.validateText(params.text, keys: keys)
        var args = ["text": params.text]
        if !keys.isEmpty { args["keys"] = keys.joined(separator: ",") }
        _ = try await agentOp(params.udid, connection: connection, capability: "keyboard",
                              missing: "Typing into the simulator isn't available", SimWorkerRequest(op: "text", args: args))
    }

    /// `simulator.app`: validate, require a booted device, then `simctl launch|terminate <udid> <bundle id>` or
    /// `simctl openurl <udid> <url>` (argv, never a shell; values never start with `-`).
    func app(_ params: SimulatorAppParams) async throws {
        try validator(params.udid)
        let arguments = try Self.appArguments(params)
        guard let state = try await provider.state(of: params.udid) else {
            throw ProtocolError(code: .notFound, message: "No such simulator")
        }
        guard state == .booted else {
            throw ProtocolError(code: .invalidRequest, message: "Boot the simulator first")
        }
        try await provider.run(arguments)
    }

    /// The simctl argv for `params` (validated), `invalidRequest` when the value isn't acceptable.
    static func appArguments(_ params: SimulatorAppParams) throws -> [String] {
        switch params.action {
        case .launch, .terminate:
            guard isBundleID(params.value) else { throw ProtocolError(code: .invalidRequest, message: "Invalid bundle id") }
            return [params.action == .launch ? "launch" : "terminate", params.udid, params.value]
        case .openURL:
            guard isOpenableURL(params.value) else { throw ProtocolError(code: .invalidRequest, message: "Invalid URL") }
            return ["openurl", params.udid, params.value]
        }
    }

    /// `[A-Za-z0-9.-]{1,255}`, not starting with `-` (simctl would read it as an option).
    static func isBundleID(_ value: String) -> Bool {
        guard (1...maxBundleIDLength).contains(value.utf8.count), !value.hasPrefix("-") else { return false }
        return value.utf8.allSatisfy { byte in
            (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte) || (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(byte)
                || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte) || byte == UInt8(ascii: ".") || byte == UInt8(ascii: "-")
        }
    }

    /// ≤2048 bytes, a scheme (`[A-Za-z][A-Za-z0-9+.-]*:` and something after it), no whitespace or control characters,
    /// not starting with `-`.
    static func isOpenableURL(_ value: String) -> Bool {
        guard !value.isEmpty, value.utf8.count <= maxURLLength, !value.hasPrefix("-") else { return false }
        let forbidden = CharacterSet.whitespacesAndNewlines.union(.controlCharacters).union(.illegalCharacters)
        guard value.unicodeScalars.allSatisfy({ !forbidden.contains($0) }) else { return false }
        guard let colon = value.firstIndex(of: ":"), colon != value.startIndex, value.index(after: colon) != value.endIndex else {
            return false
        }
        let scheme = value[..<colon]
        guard let first = scheme.unicodeScalars.first, first.isASCII, CharacterSet.letters.contains(first) else { return false }
        return scheme.unicodeScalars.allSatisfy { scalar in
            scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar) || "+.-".unicodeScalars.contains(scalar))
        }
    }

    /// `invalidRequest` unless `text` is ≤1000 characters of US-layout printable ASCII, newline or tab, and `keys` ≤100
    /// allow-listed names, not both empty.
    static func validateText(_ text: String, keys: [String]) throws {
        guard !(text.isEmpty && keys.isEmpty), text.count <= maxTextCharacters else {
            throw ProtocolError(code: .invalidRequest, message: "Invalid text")
        }
        let typeable = text.allSatisfy { character in
            if character == "\n" || character == "\r\n" || character == "\r" || character == "\t" { return true }
            guard character.unicodeScalars.count == 1, let scalar = character.unicodeScalars.first else { return false }
            return (0x20...0x7E).contains(scalar.value)
        }
        guard typeable else { throw ProtocolError(code: .invalidRequest, message: "Invalid text") }
        guard keys.count <= maxTextKeys, keys.allSatisfy({ textKeys.contains($0) }) else {
            throw ProtocolError(code: .invalidRequest, message: "Invalid key")
        }
    }

    /// The worker's `uiTree` result → `SimulatorUITree`; unreadable → `simulatorUnavailable`.
    static func uiTree(from result: [String: String]) throws -> SimulatorUITree {
        guard let width = result["width"].flatMap({ Int($0) }), let height = result["height"].flatMap({ Int($0) }),
              width >= 0, height >= 0, let json = result["elements"],
              let elements = try? JSONDecoder().decode([SimulatorUIElement].self, from: Data(json.utf8)) else {
            throw ProtocolError(code: .simulatorUnavailable, message: "The simulator returned an unreadable UI tree")
        }
        guard width > 0, height > 0, elements.count <= maxUITreeElements,
              elements.allSatisfy({ [$0.x, $0.y, $0.w, $0.h].allSatisfy { $0.isFinite && (0...1).contains($0) } }) else {
            throw ProtocolError(code: .simulatorUnavailable, message: "The simulator returned an invalid accessibility tree")
        }
        let app = ForeignText.line(result["app"] ?? "", max: AppControl.maxNameBytes).trimmingCharacters(in: .whitespaces)
        return SimulatorUITree(width: width, height: height, elements: elements, app: app.isEmpty ? nil : app)
    }

    /// Most elements a worker tree may carry; more is refused whole.
    static let maxUITreeElements = 2000

    /// The attached worker's ok reply to `request`, when `connection` may drive it (as `input`) and its hello advertises
    /// `capability` (else `simulatorUnavailable` "<missing>[: <hello reason>]"). Worker ok:false → `simulatorUnavailable`
    /// with its message; a thrown worker error (fused, crashed, timed out) passes through.
    private func agentOp(_ udid: String, connection: UUID?, capability: String, missing: String,
                         _ request: SimWorkerRequest) async throws -> SimWorkerReply {
        let worker = try heldWorker(udid, connection: connection, refusal: "Attach the simulator first")
        guard try await worker.capabilities().contains(capability) else {
            let reason = await worker.helloReasons()[capability]
            throw ProtocolError(code: .simulatorUnavailable, message: reason.map { "\(missing): \($0)" } ?? missing)
        }
        let reply = try await worker.send(request)
        guard reply.ok else {
            throw ProtocolError(code: .simulatorUnavailable, message: reply.message ?? "The simulator refused \(request.op)")
        }
        return reply
    }
}
