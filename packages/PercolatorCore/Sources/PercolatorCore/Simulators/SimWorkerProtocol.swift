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
}

extension SimWorking {
    func invalidateCapabilities() async {}
    func helloReasons() async -> [String: String] { [:] }
}
