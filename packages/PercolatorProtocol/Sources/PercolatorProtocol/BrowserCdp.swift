import Foundation

/// `browser.cdp` (76, #318): one Chrome DevTools Protocol call an agent's browser tool makes on a tab its session holds.
/// Tool connections only (the daemon refuses it for every other connection), method allowlisted daemon-side. Decoding
/// refuses a call `validationProblem` names, so a hostile frame never reaches the daemon's handler.
public struct BrowserCdpParams: Codable, Hashable, Sendable {
    public static let maxMethodBytes = 128
    /// Largest `params` JSON (the host's script cap is 64 KiB; the rest is the call's other fields).
    public static let maxParamsBytes = 80 * 1024

    public var tabID: BrowserTabID
    /// `Domain.command`, e.g. `Runtime.evaluate`.
    public var method: String
    /// A JSON object; nil = none.
    public var params: JSONValue?
    /// A script that only reads the page (261, #1680): it runs while the person holds the tab, any other is refused. A
    /// malformed value reads nil, so as one that acts.
    public var reads: Bool?
    /// Where a page input acts (263, #1682), for the cursor clients draw. A malformed value reads nil: no cursor.
    public var pointer: BrowserAgentPointer?

    public init(tabID: BrowserTabID, method: String, params: JSONValue? = nil, reads: Bool? = nil, pointer: BrowserAgentPointer? = nil) {
        self.pointer = pointer
        self.reads = reads
        self.tabID = tabID
        self.method = method
        self.params = params
    }

    private enum CodingKeys: String, CodingKey {
        case tabID, method, params, reads, pointer
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        tabID = try container.decode(BrowserTabID.self, forKey: .tabID)
        method = try container.decode(String.self, forKey: .method)
        let decoded = try container.decodeIfPresent(JSONValue.self, forKey: .params)
        params = decoded == .null ? nil : decoded
        reads = (try? container.decodeIfPresent(Bool.self, forKey: .reads)) ?? nil
        pointer = (try? container.decodeIfPresent(BrowserAgentPointer.self, forKey: .pointer)) ?? nil
        if let problem = validationProblem() {
            throw DecodingError.dataCorrupted(DecodingError.Context(codingPath: decoder.codingPath, debugDescription: problem))
        }
    }

    /// Why this call can't go to a browser, or nil: `method` is ASCII letters/digits and dots, `Domain.command` (a dot,
    /// none at either end), at most `maxMethodBytes`; `params` a JSON object of at most `maxParamsBytes`.
    public func validationProblem() -> String? {
        let dot = UInt8(ascii: ".")
        let bytes = Array(method.utf8)
        let allowed = bytes.allSatisfy { (0x30...0x39).contains($0) || (0x41...0x5A).contains($0) || (0x61...0x7A).contains($0) || $0 == dot }
        guard !bytes.isEmpty, bytes.count <= Self.maxMethodBytes, allowed, bytes.contains(dot), bytes.first != dot, bytes.last != dot else {
            return "A CDP method is Domain.command: letters, digits and dots, at most \(Self.maxMethodBytes) bytes"
        }
        guard let params else { return nil }
        guard case .object = params else { return "CDP params must be a JSON object" }
        guard Self.encodedSize(params) <= Self.maxParamsBytes else { return "CDP params are over \(Self.maxParamsBytes / 1024) KiB" }
        return nil
    }

    /// `value`'s JSON size in bytes (Int.max if it can't be encoded).
    public static func encodedSize(_ value: JSONValue) -> Int {
        (try? JSONEncoder().encode(value).count) ?? Int.max
    }
}

/// `browser.cdp`'s answer: the CDP `result`, or the `error` the page side answered (not a protocol failure).
public struct BrowserCdpResult: Codable, Hashable, Sendable {
    public var result: JSONValue?
    public var error: BrowserCdpError?
    /// The call was held back while the cursor went to its `pointer` (263, #1682): the page may have changed since the tool looked.
    /// nil = it wasn't, or a malformed value.
    public var waited: Bool?

    public init(result: JSONValue? = nil, error: BrowserCdpError? = nil, waited: Bool? = nil) {
        self.result = result
        self.error = error
        self.waited = waited
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        result = try container.decodeIfPresent(JSONValue.self, forKey: .result)
        error = try container.decodeIfPresent(BrowserCdpError.self, forKey: .error)
        waited = (try? container.decodeIfPresent(Bool.self, forKey: .waited)) ?? nil
    }
}

/// A CDP error object (`{code, message}`).
public struct BrowserCdpError: Codable, Hashable, Sendable {
    public var code: Int?
    public var message: String

    public init(code: Int?, message: String) {
        self.code = code
        self.message = message
    }
}
