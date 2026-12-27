import Foundation
@testable import PercolatorProtocol

/// Version 250's message field pins (#1644): 249's plus notes on page elements.
extension WireSurfaceTests {
    static let messageFieldSurfaces250: [String: [String]] = messageFieldSurfaces249.merging([
        "BrowserTab": ((messageFieldSurfaces249["BrowserTab"] ?? []) + ["noteCount", "notesAgent", "openedBy"]).sorted(),
        "UserMessage": ((messageFieldSurfaces249["UserMessage"] ?? []) + ["notes"]).sorted(),
        "QueuedPrompt": ((messageFieldSurfaces249["QueuedPrompt"] ?? []) + ["notes"]).sorted(),
        "PromptNotes": ["message", "notes"],
        "PromptNote": ["id", "image", "target", "text", "view"],
        "PromptNoteTarget": ["element", "kind"],
        "PageElement": ["height", "html", "isForeignFrame", "isShown", "label", "role", "selector", "styles", "tag", "text", "width", "x", "y"],
        "PageView": ["height", "scrollX", "scrollY", "url", "width"],
        "BrowserNotes": ["notes", "sessionID", "tabID"],
        "PageElementQuery": ["move", "selector", "x", "y"],
        "BrowserNoteLookupParams": ["hover", "query", "tabID"],
        "BrowserNoteFound": ["element", "superseded", "view"],
        "BrowserNoteAddParams": ["query", "tabID", "text"],
        "BrowserNoteEditParams": ["id", "tabID", "text"],
        "BrowserNoteTarget": ["id", "tabID"],
        "BrowserNoteAgentParams": ["agentID", "tabID"],
        "BrowserNoteSendParams": ["delivery", "lastViewed", "message", "tabID"],
    ]) { $1 }

    /// The keys of 250's new and changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields250() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let agent = AgentID(host: HostID(rawValue: "h"), local: "a")
        let view = PageView(url: "u", width: 1, height: 1, scrollX: 0, scrollY: 0)
        let element = PageElement(selector: ["a"], tag: "a", x: 0, y: 0, width: 0, height: 0)
        let target = PromptNoteTarget.element(element)
        let note = PromptNote(id: "n", text: "t", target: target, view: view, image: 1)
        let notes = PromptNotes(message: "m", notes: [note])
        let query = PageElementQuery(x: 0, y: 0, selector: ["a"], move: .child)
        let tab = BrowserTab(id: browserTab, url: "u", openedBy: agent, notesAgent: agent, noteCount: 1)
        let message = UserMessage(id: "u", text: "t", parentToolUseID: nil, notes: notes)
        let queued = QueuedPrompt(id: "q", text: "t", queuedAt: Date(timeIntervalSince1970: 0), notes: notes)
        return try [
            "BrowserTab": Set(messageFieldSurfaces249["BrowserTab"] ?? []).union(keys(tab)).sorted(),
            "UserMessage": Set(messageFieldSurfaces249["UserMessage"] ?? []).union(keys(message)).sorted(),
            "QueuedPrompt": Set(messageFieldSurfaces249["QueuedPrompt"] ?? []).union(keys(queued)).sorted(),
            "PromptNotes": keys(notes),
            "PromptNote": keys(note),
            "PromptNoteTarget": keys(target),
            "PageElement": keys(element),
            "PageView": keys(view),
            "BrowserNotes": keys(BrowserNotes(sessionID: session.id, tabID: browserTab, notes: [note])),
            "PageElementQuery": keys(query),
            "BrowserNoteLookupParams": keys(BrowserNoteLookupParams(tabID: browserTab, query: query, hover: true)),
            "BrowserNoteFound": keys(BrowserNoteFound(view: view, element: element, superseded: true)),
            "BrowserNoteAddParams": keys(BrowserNoteAddParams(tabID: browserTab, query: query, text: "t")),
            "BrowserNoteEditParams": keys(BrowserNoteEditParams(tabID: browserTab, id: "n", text: "t")),
            "BrowserNoteTarget": keys(BrowserNoteTarget(tabID: browserTab, id: "n")),
            "BrowserNoteAgentParams": keys(BrowserNoteAgentParams(tabID: browserTab, agentID: agent)),
            "BrowserNoteSendParams": keys(BrowserNoteSendParams(tabID: browserTab, message: "m", lastViewed: agent, delivery: .now)),
        ]
    }
}
