import Foundation
import PercolatorProtocol

enum LinkPreviewURL {
    static let maxBytes = 2048

    /// Validates (http/https, host present, no userinfo, at most 2048 bytes) and normalises (lowercased scheme and host,
    /// fragment dropped). Throws `ProtocolError(.invalidRequest)`.
    static func normalized(_ raw: String) throws -> URL {
        func refuse(_ why: String) -> ProtocolError { ProtocolError(code: .invalidRequest, message: "link.preview: \(why)") }
        guard raw.utf8.count <= maxBytes else { throw refuse("URL too long") }
        guard var components = URLComponents(string: raw), let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else { throw refuse("only http and https links") }
        guard let host = components.host, !host.isEmpty else { throw refuse("no host") }
        guard components.user == nil, components.password == nil else { throw refuse("credentials in URL") }
        components.scheme = scheme
        components.host = host.lowercased()
        components.fragment = nil
        guard let url = components.url else { throw refuse("unparsable URL") }
        return url
    }
}
