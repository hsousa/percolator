import Foundation

/// `link.preview` params. Added in 43 (#228).
public struct LinkPreviewParams: Codable, Hashable, Sendable {
    public var url: String
    public init(url: String) { self.url = url }
}

/// What a resolved link points at. Tolerant: an unknown kind from a newer peer decodes as `.generic`. Added in 43 (#228).
public enum LinkPreviewKind: String, Codable, Hashable, Sendable, CaseIterable {
    case githubIssue, githubPullRequest, githubRepo, githubCommit, generic

    public init(from decoder: any Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = LinkPreviewKind(rawValue: raw) ?? .generic
    }
}

/// Lifecycle state of the linked item. Added in 43 (#228).
public enum LinkPreviewState: String, Codable, Hashable, Sendable, CaseIterable {
    case open, closed, merged, draft
}

/// `link.preview`'s answer: a resolved link card. Added in 43 (#228).
public struct LinkPreview: Codable, Hashable, Sendable {
    public var url: String
    public var kind: LinkPreviewKind
    public var title: String
    public var subtitle: String?
    public var detail: String?
    public var number: Int?
    /// Tolerant: an unknown state from a newer peer decodes as nil.
    public var state: LinkPreviewState?
    public var author: String?
    public var date: Date?
    public var fetchedAt: Date

    public init(
        url: String, kind: LinkPreviewKind, title: String, subtitle: String? = nil, detail: String? = nil, number: Int? = nil,
        state: LinkPreviewState? = nil, author: String? = nil, date: Date? = nil, fetchedAt: Date
    ) {
        self.url = url
        self.kind = kind
        self.title = title
        self.subtitle = subtitle
        self.detail = detail
        self.number = number
        self.state = state
        self.author = author
        self.date = date
        self.fetchedAt = fetchedAt
    }

    private enum CodingKeys: String, CodingKey {
        case url, kind, title, subtitle, detail, number, state, author, date, fetchedAt
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        url = try container.decode(String.self, forKey: .url)
        kind = try container.decode(LinkPreviewKind.self, forKey: .kind)
        title = try container.decode(String.self, forKey: .title)
        subtitle = try container.decodeIfPresent(String.self, forKey: .subtitle)
        detail = try container.decodeIfPresent(String.self, forKey: .detail)
        number = try container.decodeIfPresent(Int.self, forKey: .number)
        let rawState = try? container.decodeIfPresent(String.self, forKey: .state)
        state = rawState.flatMap(LinkPreviewState.init(rawValue:))
        author = try container.decodeIfPresent(String.self, forKey: .author)
        date = try container.decodeIfPresent(Date.self, forKey: .date)
        fetchedAt = try container.decode(Date.self, forKey: .fetchedAt)
    }
}
