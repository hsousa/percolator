import CryptoKit
import Foundation
import ImageIO

/// The id of a host's persistent website data store (`WKWebsiteDataStore(forIdentifier:)`, #255): the same UUID on
/// every launch for a host, a different one per host, so cookies and storage never mix between hosts. Derived from the
/// client's `HostRef` (unique per client; a daemon's `HostID` is not unique across Macs).
public enum BrowserStoreIdentifier {
    public static func uuid(for host: HostRef) -> UUID {
        var b = Array(SHA256.hash(data: Data("percolator.browser.\(host.rawValue)".utf8)).prefix(16))
        b[6] = (b[6] & 0x0F) | 0x50 // name-based (version 5 layout)
        b[8] = (b[8] & 0x3F) | 0x80 // RFC 4122 variant
        return UUID(uuid: (b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7], b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15]))
    }
}

/// Which website data records "Clear Site Data for <host>" removes.
public enum BrowserSiteData {
    /// WebKit names a record by registrable domain (`example.com`, `localhost`): it belongs to `host` when it is that
    /// host or a parent domain of it.
    public static func matches(recordName: String, host: String) -> Bool {
        let name = recordName.lowercased()
        let host = host.lowercased()
        return !name.isEmpty && (host == name || host.hasSuffix("." + name))
    }
}

/// A page's favicon, read by the page itself as a data URL.
public enum BrowserFavicon {
    public static let maxBytes = 256 * 1024
    /// How long the page may take to fetch and read its icon (the script gives up after it).
    public static let timeoutMilliseconds = 5000
    /// What ImageIO may decode a page's icon as: raster formats only (png, ico, jpeg, gif, webp), never svg/pdf.
    public static let allowedImageTypes = ["public.png", "com.microsoft.ico", "public.jpeg", "com.compuserve.gif", "org.webmproject.webp"]

    /// True when ImageIO reads `data` as one of `allowedImageTypes` with at least one image; checked before any
    /// `NSImage` decodes page-supplied bytes.
    public static func isAllowedImage(_ data: Data) -> Bool {
        guard !data.isEmpty, let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source) as String?, allowedImageTypes.contains(type) else { return false }
        return CGImageSourceGetCount(source) > 0
    }

    /// The bytes of a base64 `data:image/…` URL, at most `maxBytes`; nil otherwise.
    public static func data(fromDataURL string: String) -> Data? {
        // Base64 is 4 characters per 3 bytes; the header (`data:image/svg+xml;base64,`) gets a fixed allowance. Checked
        // before decoding so a huge page-supplied string is never decoded.
        let maxEncoded = (maxBytes + 2) / 3 * 4 + 128
        guard string.utf8.count <= maxEncoded, string.prefix(11).lowercased() == "data:image/", let comma = string.firstIndex(of: ","), string[..<comma].hasSuffix(";base64"),
              let data = Data(base64Encoded: String(string[string.index(after: comma)...])),
              !data.isEmpty, data.count <= maxBytes else { return nil }
        return data
    }
}

/// What a browser tab shows when a load fails (#255). The session's servers next to a refused loopback load are #257.
public struct BrowserLoadFailure: Equatable, Sendable {
    public let url: String
    public let title: String
    public let detail: String?

    public init(url: String, title: String, detail: String?) {
        self.url = url
        self.title = title
        self.detail = detail
    }

    /// Nil for what isn't a failure to show: a navigation cancelled by another one, or one interrupted by a policy
    /// change (a download). A refused loopback load: "Nothing is listening on host:port"; anything else: a plain message.
    /// `refused`: the loopback forward of a remote host's tab reports the host had nothing at that port (the browser only
    /// saw a reset); `onHost` names that host in the detail line. `forwardStopped`: that forward's local listener died
    /// (this Mac's side, not the host's): never "Nothing is listening", whatever WebKit reported.
    public static func make(
        url: String, domain: String, code: Int, description: String, refused: Bool = false, onHost: String? = nil,
        forwardStopped: Bool = false
    ) -> BrowserLoadFailure? {
        if domain == NSURLErrorDomain, code == NSURLErrorCancelled { return nil }
        if domain == "WebKitErrorDomain", code == 102 { return nil }
        if forwardStopped {
            return BrowserLoadFailure(url: url, title: "Couldn't open this page", detail: "This Mac's forward to the port stopped. Try Again opens a new one.")
        }
        let isRefusal = refused || (domain == NSURLErrorDomain && code == NSURLErrorCannotConnectToHost)
        if isRefusal, BrowserURL.isLoopback(url), let place = BrowserURL.hostAndPort(url) {
            return BrowserLoadFailure(url: url, title: "Nothing is listening on \(place)", detail: onHost.map { "on \($0)" })
        }
        return BrowserLoadFailure(url: url, title: "Couldn't open this page", detail: description)
    }
}
