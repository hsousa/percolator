import Foundation

/// A titled group of entries under a detail's text: an issue's comments, a pull request's reviews, a run's steps.
/// Added in 255 (#1661).
public struct PanelDetailSection: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var title: String?
    /// Plain text under the title, such as how many entries are left out.
    public var note: String?
    public var entries: [PanelDetailEntry]

    private enum CodingKeys: String, CodingKey { case id, title, note, entries }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        title = container.lossy(forKey: .title)
        note = container.lossy(forKey: .note)
        entries = container.decodeLossyList(PanelDetailEntry.self, forKey: .entries) ?? []
    }
}

/// One entry of a detail's section: who or what, when, and its text. Added in 255 (#1661).
public struct PanelDetailEntry: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var icon: PanelIcon?
    public var badges: [PanelBadge]?
    /// An ISO 8601 date.
    public var date: String?
    /// As the detail's own: a plain-text paragraph, Markdown with `markdown`, else monospaced with `monospaced`.
    public var text: String?
    public var monospaced: Bool?
    public var markdown: Bool?

    private enum CodingKeys: String, CodingKey { case id, title, icon, badges, date, text, monospaced, markdown }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        title = try container.decode(String.self, forKey: .title)
        icon = container.lossy(forKey: .icon)
        badges = container.decodeLossyList(PanelBadge.self, forKey: .badges)
        date = container.lossy(forKey: .date)
        text = container.lossy(forKey: .text)
        monospaced = container.lossy(forKey: .monospaced)
        markdown = container.lossy(forKey: .markdown)
    }
}
