import Foundation

/// Per-project browser site approval (77, #321). A project's grants are `site` (host, lowercase) -> decision; a site the
/// project has no grant for asks the person (`browser.approval`) when an agent's browser tool first touches it.
public enum BrowserSiteDecision: String, Codable, Hashable, Sendable {
    case allow, deny
}

public struct BrowserSiteGrant: Codable, Hashable, Sendable {
    public var site: String
    public var decision: BrowserSiteDecision

    public init(site: String, decision: BrowserSiteDecision) {
        self.site = site
        self.decision = decision
    }
}

/// `browser.publicSites` (#962, ADR 0007): whether an agent's browser tools need an approval for a public site with no
/// saved decision. Private hosts (ADR 0024) and unverified callers (#547) always ask.
public enum BrowserPublicSites: String, Codable, Hashable, Sendable, CaseIterable {
    case ask, allow
}

/// `browserSites.list` answer: the project's grants plus whether decisions are saved. `persisted == false` = the daemon
/// can't use its grants file (newer, corrupt, oversized or unreadable): decisions hold for this daemon run only and the
/// file is left untouched. Nil (older daemon / absent) reads as persisted.
public struct BrowserSiteGrantList: Codable, Hashable, Sendable {
    public var grants: [BrowserSiteGrant]
    public var persisted: Bool?

    public init(grants: [BrowserSiteGrant], persisted: Bool? = nil) {
        self.grants = grants
        self.persisted = persisted
    }

    private enum CodingKeys: String, CodingKey { case grants, persisted }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        grants = try container.decode([BrowserSiteGrant].self, forKey: .grants)
        persisted = try? container.decodeIfPresent(Bool.self, forKey: .persisted)
    }
}

/// The person's answer to a `browser.approval` event. An unknown string fails decode.
public enum BrowserApprovalAnswer: String, Codable, Hashable, Sendable {
    case allow, allowOnce, deny
}

/// A pending approval, pushed as the `browser.approval` event; ends with `browser.approval.resolved` (its `id`).
public struct BrowserApprovalRequest: Codable, Hashable, Sendable, Identifiable {
    public static let maxURLBytes = 2048
    public static let maxAskerBytes = 256

    /// Request id (uuid string), host-local.
    public var id: String
    public var sessionID: SessionID
    public var tabID: BrowserTabID?
    /// Canonical project path (display + revoke key).
    public var project: String
    public var site: String
    /// The URL being acted on, reduced by the daemon to scheme, host, port and path (no userinfo, query or fragment; path
    /// cut at 512 bytes). <= `maxURLBytes`; a longer one decodes as nil.
    public var url: String?
    /// The project has no grant yet: show the account-risk note.
    public var firstGrant: Bool
    /// Who asks (94, #547): nil = the session's agent. Else a local program outside Percolator (an unverified client, ADR
    /// 0007), in the daemon's words (`PersonApprovalRequest.origin`'s); display only, never trust. Its answer covers that
    /// connection alone. Wrong type decodes nil; longer than `maxAskerBytes` is cut at a character.
    public var asker: String?

    public init(
        id: String, sessionID: SessionID, tabID: BrowserTabID? = nil, project: String, site: String, url: String? = nil,
        firstGrant: Bool = false, asker: String? = nil
    ) {
        self.id = id
        self.sessionID = sessionID
        self.tabID = tabID
        self.project = project
        self.site = site
        self.url = url
        self.firstGrant = firstGrant
        self.asker = asker
    }

    private enum CodingKeys: String, CodingKey {
        case id, sessionID, tabID, project, site, url, firstGrant, asker
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        sessionID = try container.decode(SessionID.self, forKey: .sessionID)
        tabID = try? container.decodeIfPresent(BrowserTabID.self, forKey: .tabID)
        project = try container.decode(String.self, forKey: .project)
        site = try container.decode(String.self, forKey: .site)
        let decodedURL = try? container.decodeIfPresent(String.self, forKey: .url)
        url = decodedURL.flatMap { $0.utf8.count <= Self.maxURLBytes ? $0 : nil }
        firstGrant = (try? container.decodeIfPresent(Bool.self, forKey: .firstGrant)) ?? false
        let decodedAsker = try? container.decodeIfPresent(String.self, forKey: .asker)
        asker = decodedAsker.map { PersonApprovalRequest.cut($0, to: Self.maxAskerBytes) }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(sessionID, forKey: .sessionID)
        try container.encodeIfPresent(tabID, forKey: .tabID)
        try container.encode(project, forKey: .project)
        try container.encode(site, forKey: .site)
        try container.encodeIfPresent(url, forKey: .url)
        try container.encode(firstGrant, forKey: .firstGrant)
        try container.encodeIfPresent(asker, forKey: .asker)
    }
}

/// `browserSites.list`: the project's grants -> `.browserSiteGrants`.
public struct BrowserSitesProject: Codable, Hashable, Sendable {
    public var project: String

    public init(project: String) {
        self.project = project
    }
}

/// `browserSites.revoke`: drop the project's grant for `site` (it asks again next time, except a public site under `browser.publicSites` allow) -> `.accepted`.
public struct BrowserSitesRevokeParams: Codable, Hashable, Sendable {
    public var project: String
    public var site: String

    public init(project: String, site: String) {
        self.project = project
        self.site = site
    }
}

/// `browserSites.answer`: answer a pending approval -> `.accepted`.
public struct BrowserSitesAnswerParams: Codable, Hashable, Sendable {
    public var requestID: String
    public var answer: BrowserApprovalAnswer

    public init(requestID: String, answer: BrowserApprovalAnswer) {
        self.requestID = requestID
        self.answer = answer
    }
}

/// `browserSites.clear`: clear cookies and storage for `site` in the browser profile (every project's; `project` is
/// informational) -> `.accepted`. Grants are untouched.
public struct BrowserSitesClearParams: Codable, Hashable, Sendable {
    public var project: String
    public var site: String

    public init(project: String, site: String) {
        self.project = project
        self.site = site
    }
}
