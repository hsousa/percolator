/// `browser.sectionAction` (268, #1707, ADR 0073): the person clicked Show Session or Start Session in Percolator's section of
/// the issue page in `tabID`. One-shot, no state: sent only to the connection whose input made the click, which does what its
/// own button for `item` does.
public struct BrowserSectionAction: Codable, Hashable, Sendable {
    /// The tab's session, not the issue's.
    public var sessionID: SessionID
    public var tabID: BrowserTabID
    public var item: WorkItem

    public init(sessionID: SessionID, tabID: BrowserTabID, item: WorkItem) {
        self.sessionID = sessionID
        self.tabID = tabID
        self.item = item
    }
}
