import Foundation

/// One request line from the daemon (NDJSON on stdin). Same JSON as the daemon's `SimWorkerRequest`; duplicated here
/// because this library must not import Core (`WorkerWireCompatibilityTests` pins the two together).
public struct WorkerRequest: Decodable, Sendable, Equatable {
    public var id: Int
    public var op: String
    public var udid: String
    public var args: [String: String]

    public init(id: Int, op: String, udid: String = "", args: [String: String] = [:]) {
        self.id = id
        self.op = op
        self.udid = udid
        self.args = args
    }

    private enum CodingKeys: String, CodingKey { case id, op, udid, args }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(Int.self, forKey: .id)
        op = try container.decode(String.self, forKey: .op)
        udid = try container.decodeIfPresent(String.self, forKey: .udid) ?? ""
        args = try container.decodeIfPresent([String: String].self, forKey: .args) ?? [:]
    }
}

/// One reply line (NDJSON on stdout), matched to its request by `id`.
public struct WorkerReply: Encodable, Sendable, Equatable {
    public var id: Int
    public var ok: Bool
    public var message: String?
    public var result: [String: String]?

    public init(id: Int, ok: Bool, message: String? = nil, result: [String: String]? = nil) {
        self.id = id
        self.ok = ok
        self.message = message
        self.result = result
    }

    public static func success(_ id: Int, _ result: [String: String]? = nil) -> WorkerReply {
        WorkerReply(id: id, ok: true, result: result)
    }

    public static func failure(_ id: Int, _ message: String) -> WorkerReply {
        WorkerReply(id: id, ok: false, message: message)
    }
}
