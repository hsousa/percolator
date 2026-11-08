import Foundation

/// One request on the worker channel: a single JSON object per line on the child's stdin (NDJSON; bytes are base64).
/// `id` and `udid` are set by `SimWorkerClient.send`.
struct SimWorkerRequest: Codable, Sendable {
    var id: Int = 0
    var op: String
    var udid: String = ""
    var args: [String: String]

    init(op: String, args: [String: String]) {
        self.op = op
        self.args = args
    }
}

/// One reply line on the child's stdout, matched to its request by `id`.
struct SimWorkerReply: Codable, Sendable {
    var id: Int
    var ok: Bool
    var message: String?
    var result: [String: String]?
}

/// One unsolicited line on the child's stdout (`{"event":"pose","degrees":N,"screen":"cover|inner","angle":A}`, no `id`):
/// the worker saw a foldable's pose change that no op of ours caused (#350). Same JSON as the kit's `WorkerPoseEvent`.
struct SimWorkerEvent: Codable, Sendable, Equatable {
    var event: String
    var degrees: Int?
    var screen: String?
    var angle: Double?
}

/// A decoded stdout line. Anything else (malformed, unknown shape) is skipped by the reader.
enum SimWorkerLine: Sendable {
    case reply(SimWorkerReply)
    case event(SimWorkerEvent)

    static func decode(_ data: Data) -> SimWorkerLine? {
        let decoder = JSONDecoder()
        if let reply = try? decoder.decode(SimWorkerReply.self, from: data) { return .reply(reply) }
        if let event = try? decoder.decode(SimWorkerEvent.self, from: data), !event.event.isEmpty { return .event(event) }
        return nil
    }
}

enum SimWorkerStatus: String, Sendable { case stopped, running, restarting, fused }

protocol SimWorking: Sendable {
    func send(_ request: SimWorkerRequest) async throws -> SimWorkerReply
    var status: SimWorkerStatus { get async }
    func stop() async
    func capabilities() async throws -> Set<String>
    func recover() async
    /// Drops the cached hello: the next `capabilities()` re-hellos (the AX helper Retry; `simulator.recover`).
    func invalidateCapabilities() async
    /// The last hello's `reason.<capability>` keys, prefix stripped; `[:]` before a hello (and after `invalidateCapabilities`).
    func helloReasons() async -> [String: String]
    /// Called, in arrival order, for each unsolicited worker event of the CURRENT child; nil clears it.
    func setEventHandler(_ handler: (@Sendable (SimWorkerEvent) -> Void)?) async
}

extension SimWorking {
    func invalidateCapabilities() async {}
    func helloReasons() async -> [String: String] { [:] }
    func setEventHandler(_ handler: (@Sendable (SimWorkerEvent) -> Void)?) async {}
}
