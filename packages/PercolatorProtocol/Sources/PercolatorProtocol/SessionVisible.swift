import Foundation

/// `session.visible` (#728): every session this connection shows now (replaces the last set; empty = none). Added in 102.
public struct SessionVisibleParams: Codable, Hashable, Sendable {
    public var sessionIDs: [SessionID]
    /// The panel tabs this connection shows now (#1418, ADR 0050): a hidden panel tab backs off its refreshes. Nil = none
    /// (an older client, which draws no panels). Malformed reads nil. Added in 204.
    public var panelTabIDs: [PanelTabID]?

    public init(sessionIDs: [SessionID], panelTabIDs: [PanelTabID]? = nil) {
        self.sessionIDs = sessionIDs
        self.panelTabIDs = panelTabIDs
    }

    private enum CodingKeys: String, CodingKey { case sessionIDs, panelTabIDs }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sessionIDs = try container.decode([SessionID].self, forKey: .sessionIDs)
        panelTabIDs = (try? container.decodeIfPresent([PanelTabID].self, forKey: .panelTabIDs)) ?? nil
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(sessionIDs, forKey: .sessionIDs)
        try container.encodeIfPresent(panelTabIDs, forKey: .panelTabIDs)
    }
}
