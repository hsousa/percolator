import Foundation
import PercolatorProtocol

/// What Add Host's link field holds: nothing yet, a link it can't use (and why), or a link and what it says. Pure, so
/// the sheet shows what a link says before anything connects.
enum InvitationLinkInput: Equatable, Sendable {
    case empty
    case invalid(String)
    case valid(InvitationPreview)

    var preview: InvitationPreview? {
        if case .valid(let preview) = self { preview } else { nil }
    }

    var error: String? {
        if case .invalid(let message) = self { message } else { nil }
    }

    /// `scheme` is this build's (`percolator-dev` in Debug): a link for the other build is refused, as the system
    /// would hand it to the other app.
    static func evaluate(_ text: String, now: Date, scheme: String = PairingLink.currentScheme) -> InvitationLinkInput {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return .empty }
        let link: PairingLink
        do {
            link = try PairingLink.parse(text)
        } catch {
            return .invalid(message(for: error, scheme: scheme))
        }
        guard link.scheme == scheme else { return .invalid(wrongBuild(link: link.scheme)) }
        return .valid(InvitationPreview(link: link, now: now))
    }

    static func message(for failure: PairingLink.Failure, scheme: String = PairingLink.currentScheme) -> String {
        switch failure {
        case .notAPairingLink:
            String(localized: "This isn't an invitation link. Invitation links start with \(scheme)://pair.")
        case .unsupportedVersion:
            String(localized: "This link needs a newer Percolator. Update this Mac, then open it again.")
        case .invalidHostKey:
            String(localized: "The link's host key is damaged. Copy the whole link again.")
        case .invalidToken:
            String(localized: "The link's invitation is damaged. Copy the whole link again.")
        case .invalidExpiry:
            String(localized: "The link's expiry is damaged. Copy the whole link again.")
        case .noRoutes:
            String(localized: "The link has no address to connect to. Ask for a new one.")
        case .tooManyRoutes:
            String(localized: "The link has more addresses than Percolator accepts. Ask for a new one.")
        case .invalidRoute:
            String(localized: "One of the link's addresses isn't a ws:// or wss:// address. Ask for a new one.")
        case .nameTooLong:
            String(localized: "The link's host name is too long. Ask for a new one.")
        case .tooLong:
            String(localized: "This link is too long to be an invitation.")
        }
    }

    /// A link made by (and for) the other build: Release links open Percolator, Debug links Percolator Dev.
    static func wrongBuild(link scheme: String) -> String {
        scheme == PairingLink.debugScheme
            ? String(localized: "This link is for Percolator Dev (a development build). Open it there.")
            : String(localized: "This link is for Percolator, not this development build. Open it there.")
    }
}

/// What the sheet shows of a parsed link before connecting: who (name), where (addresses) and which key.
struct InvitationPreview: Equatable, Sendable {
    let link: PairingLink
    /// The link's host name, else its first address's host.
    let defaultName: String
    let routeCount: Int
    let fingerprint: String
    /// The link's (advisory) expiry has passed: the host decides, so Connect stays.
    let looksExpired: Bool

    init(link: PairingLink, now: Date) {
        self.link = link
        defaultName = link.hostName ?? link.urls.first.flatMap { URL(string: $0)?.host() } ?? ""
        routeCount = link.urls.count
        fingerprint = Self.fingerprint(link.hostKey)
        looksExpired = link.expiresAt <= now
    }

    /// The key's first four and last two bytes in hex, e.g. "3f9a 71c0 … d2e1".
    static func fingerprint(_ key: Data) -> String {
        let hex = key.map { String(format: "%02x", $0) }
        guard hex.count >= 6 else { return hex.joined() }
        return "\(hex[0])\(hex[1]) \(hex[2])\(hex[3]) … \(hex[hex.count - 2])\(hex[hex.count - 1])"
    }

    var addresses: String {
        routeCount == 1 ? String(localized: "1 address") : String(localized: "\(routeCount) addresses")
    }

    /// The link's identity: a different link (another key or token) resets the name to its default.
    var identity: Data { link.hostKey + link.token }

    /// "studio.local:7420, 100.64.0.2:7420": what the sheet says it tried.
    static func routeList(_ urls: [URL]) -> String {
        urls.map { url in
            let host = url.host() ?? url.absoluteString
            return url.port.map { "\(host):\($0)" } ?? host
        }
        .formatted(.list(type: .and))
    }
}
