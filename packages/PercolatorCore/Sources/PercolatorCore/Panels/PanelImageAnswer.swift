import Foundation
import PercolatorProtocol

/// What a panel printed for an `image` event (ADR 0071): `{panelAPI, image: null | {url, headers}}`. Null, or no `url`: the
/// address as written. The headers may hold a login: they are never logged, kept, or sent to a client or an agent.
struct PanelImageAnswer: Sendable, Equatable {
    struct Invalid: Error, Equatable { var message: String }

    static let maxHeaders = 16
    /// Names and values together, in UTF-8 bytes.
    static let maxHeaderBytes = 8 * 1024
    /// Headers that describe the connection, not the request: the daemon's to set.
    private static let refusedNames: Set<String> = [
        "host", "connection", "content-length", "transfer-encoding", "upgrade", "keep-alive", "te", "trailer", "expect",
    ]

    var url: String?
    var headers: [String: String] = [:]

    init(url: String? = nil, headers: [String: String] = [:]) {
        self.url = url
        self.headers = headers
    }

    init(printed: Data, panelAPI: Int) throws(Invalid) {
        guard !printed.isEmpty else { throw Invalid(message: "The panel printed nothing") }
        guard let value = try? JSONDecoder().decode(JSONValue.self, from: printed), case .object(let object) = value, let image = object["image"] else {
            throw Invalid(message: "The panel didn't print an object with image, null or {url, headers}")
        }
        guard object["panelAPI"] == .number(Double(panelAPI)) else {
            throw Invalid(message: "The panel's image needs panelAPI \(panelAPI), as panel.json declares")
        }
        guard image != .null else { return }
        guard case .object(let fields) = image else { throw Invalid(message: "The panel's image isn't null or {url, headers}") }
        if let given = fields["url"], given != .null {
            guard let text = given.stringValue, text.utf8.count <= PanelImageParams.maxURLBytes, let parsed = URL(string: text),
                  PanelImageAddress.host(of: parsed) != nil
            else { throw Invalid(message: "The panel's image url isn't an https address") }
            url = text
        }
        if let given = fields["headers"], given != .null { headers = try Self.headers(given) }
    }

    /// Names are HTTP tokens, values one line; a name twice (in any case) is refused. The message never quotes a value.
    private static func headers(_ value: JSONValue) throws(Invalid) -> [String: String] {
        guard case .object(let fields) = value, fields.count <= maxHeaders else {
            throw Invalid(message: "The panel's image headers isn't an object of at most \(maxHeaders) texts")
        }
        var headers: [String: String] = [:]
        var names: Set<String> = []
        var bytes = 0
        for (name, value) in fields.sorted(by: { $0.key < $1.key }) {
            let lower = name.lowercased()
            guard !name.isEmpty, name.utf8.allSatisfy(isTokenByte), !refusedNames.contains(lower), !lower.hasPrefix("proxy-"), names.insert(lower).inserted else {
                throw Invalid(message: "The panel's image headers can't set \(PanelManifest.clean(name, limit: 100) ?? "an unnamed one")")
            }
            guard let text = value.stringValue, text.utf8.allSatisfy({ $0 == 0x09 || (0x20...0x7e).contains($0) }) else {
                throw Invalid(message: "The panel's image header \(name) isn't one line of ASCII text")
            }
            bytes += name.utf8.count + text.utf8.count
            headers[name] = text
        }
        guard bytes <= maxHeaderBytes else { throw Invalid(message: "The panel's image headers are larger than \(maxHeaderBytes / 1024) KB") }
        return headers
    }

    /// RFC 9110 `tchar`.
    private static func isTokenByte(_ byte: UInt8) -> Bool {
        (0x30...0x39).contains(byte) || (0x41...0x5a).contains(byte) || (0x61...0x7a).contains(byte) || "!#$%&'*+-.^_`|~".utf8.contains(byte)
    }
}
