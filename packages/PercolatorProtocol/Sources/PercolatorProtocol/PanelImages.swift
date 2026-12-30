import Foundation

/// `panel.image`: the picture at `url`, an image a detail's Markdown in the tab names (ADR 0071). The daemon fetches it, and
/// only from a host the person allowed for the tab's panel (`PanelView.imageHosts`). Answered `.panelImage`, a refusal or a
/// failure included. Person only: never from a tool connection. Added in 259 (#1663).
public struct PanelImageParams: Codable, Hashable, Sendable {
    /// The longest address asked for, in UTF-8 bytes.
    public static let maxURLBytes = 8 * 1024

    public var sessionID: SessionID
    public var tabID: PanelTabID
    public var url: String

    public init(sessionID: SessionID, tabID: PanelTabID, url: String) {
        self.sessionID = sessionID
        self.tabID = tabID
        self.url = url
    }
}

/// What a `panel.image` came to. Added in 259 (#1663).
public struct PanelImage: Codable, Hashable, Sendable {
    public enum State: String, Codable, Hashable, Sendable, CaseIterable {
        case loaded
        /// The person hasn't allowed the address's host for this panel.
        case notAllowed
        /// The address breaks a rule (not https, a private network): trying again changes nothing.
        case refused
        /// It couldn't be loaded this time.
        case failed

        /// Tolerant: a state from a newer daemon reads `failed`.
        public init(from decoder: any Decoder) throws {
            self = State(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .failed
        }
    }

    /// The largest `data`: its base64 fits a frame.
    public static let maxBytes = 8 * 1024 * 1024
    /// The largest picture sent and drawn: 2048 x 2048, or as many pixels in another shape, so a long screenshot stays readable.
    static let maxPixels = 1 << 22
    /// What a layer still draws in one piece.
    static let maxEdge = 8192

    /// The long edge a picture of this size is sent and drawn with: its own when it fits. For the daemon and clients.
    public static func longEdge(width: Int, height: Int) -> Int {
        let long = Double(max(width, height))
        let scale = min(1, Double(maxEdge) / long, (Double(maxPixels) / (Double(width) * Double(height))).squareRoot())
        return max(1, Int(long * scale))
    }

    public var state: State
    /// The picture when `loaded`: PNG, JPEG or an animated GIF, at most `maxBytes`.
    public var data: Data?
    /// Why it isn't loaded, for the person.
    public var message: String?

    public init(state: State, data: Data? = nil, message: String? = nil) {
        self.state = state
        self.data = data
        self.message = message
    }

    private enum CodingKeys: String, CodingKey { case state, data, message }

    /// Tolerant: `loaded` without readable data reads `failed`.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        state = try container.decode(State.self, forKey: .state)
        data = container.lossy(forKey: .data)
        message = container.lossy(forKey: .message)
        if state == .loaded, data == nil { state = .failed }
    }
}

/// `panel.setImageHost`: the person allows `host`'s images in a panel, or takes that back (ADR 0071). The panel is the one a
/// tab runs (`sessionID` and `tabID`), or `panel` as Settings lists it (of `projectID`, nil: the host's own); exactly one of the
/// two forms, else `invalidRequest`. Answered `.accepted`; the panel's tabs get a `panel.view`. Person only: never from a
/// tool connection. Strict: a malformed id fails the request, never names another panel. Added in 259 (#1663).
public struct PanelImageHostParams: Codable, Hashable, Sendable {
    public var sessionID: SessionID?
    public var tabID: PanelTabID?
    public var panel: String?
    public var projectID: ProjectID?
    /// As `PanelImageAddress.host` reads it from an address.
    public var host: String
    public var allowed: Bool

    public init(sessionID: SessionID, tabID: PanelTabID, host: String, allowed: Bool) {
        self.sessionID = sessionID
        self.tabID = tabID
        self.host = host
        self.allowed = allowed
    }

    public init(panel: String, projectID: ProjectID?, host: String, allowed: Bool) {
        self.panel = panel
        self.projectID = projectID
        self.host = host
        self.allowed = allowed
    }
}

/// THE reading of a remote image's address, for the daemon's gate and what clients show (ADR 0071).
public enum PanelImageAddress {
    /// The host an image is allowed by: lowercase, punycode for an international name, without a trailing dot. Nil: not an
    /// https address that can be asked for (another scheme or port, a user name, no host).
    public static func host(of url: URL) -> String? {
        guard url.scheme?.lowercased() == "https", url.user == nil, url.password == nil, url.port == nil || url.port == 443,
              var host = URLComponents(url: url, resolvingAgainstBaseURL: true)?.encodedHost?.lowercased() else { return nil }
        while host.hasSuffix(".") { host.removeLast() }
        return isValid(host: host) ? host : nil
    }

    /// A host as `host(of:)` gives it.
    public static func isValid(host: String) -> Bool {
        guard !host.isEmpty, host.utf8.count <= 253, !host.hasSuffix(".") else { return false }
        return host.utf8.allSatisfy { byte in
            (0x30...0x39).contains(byte) || (0x61...0x7a).contains(byte) || [0x2d, 0x2e, 0x5f, 0x3a, 0x5b, 0x5d].contains(byte)
        }
    }
}
