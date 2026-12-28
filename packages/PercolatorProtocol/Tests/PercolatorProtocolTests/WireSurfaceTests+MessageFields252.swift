import Foundation
@testable import PercolatorProtocol

/// Version 252's message field pins (#1648): 251's plus notes on an app's controls.
extension WireSurfaceTests {
    static let messageFieldSurfaces252: [String: [String]] = messageFieldSurfaces251.merging([
        "SimulatorTab": ["id", "noteCount", "notesAgent", "openedBy", "udid"],
        "SimulatorUITree": ["app", "elements", "height", "width"],
        "PromptNote": ["id", "image", "screen", "target", "text", "view"],
        "PromptNoteTarget": ["control", "element", "kind"],
        "AppControl": ["app", "height", "identifier", "isSpot", "label", "role", "width", "x", "y"],
        "DeviceScreen": ["height", "mark", "name", "udid", "width"],
        "SimulatorNotes": ["notes", "sessionID", "tabID"],
        "SimulatorNotesTarget": ["sessionID", "tabID"],
        "SimulatorNoteAddParams": ["control", "sessionID", "tabID", "text", "udid", "x", "y"],
        "SimulatorNoteEditParams": ["id", "sessionID", "tabID", "text"],
        "SimulatorNoteTarget": ["id", "sessionID", "tabID"],
        "SimulatorNoteAgentParams": ["agentID", "sessionID", "tabID"],
        "SimulatorNoteSendParams": ["delivery", "lastViewed", "message", "sessionID", "tabID"],
    ]) { $1 }

    /// The keys of 252's new and changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields252() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let agent = AgentID(host: HostID(rawValue: "h"), local: "a")
        let view = PageView(url: "u", width: 1, height: 1, scrollX: 0, scrollY: 0)
        let element = PageElement(selector: ["a"], tag: "a", x: 0, y: 0, width: 0, height: 0)
        let control = AppControl(role: "Button", x: 0, y: 0, width: 0, height: 0)
        let screen = DeviceScreen(udid: "U", name: "d", width: 1, height: 1, mark: "m")
        let note = PromptNote(id: "n", text: "t", target: .control(control), view: view, screen: screen, image: 1)
        let id = session.id, tabID = simulatorTab
        return try [
            "SimulatorTab": keys(SimulatorTab(id: tabID, udid: "U", openedBy: agent, notesAgent: agent, noteCount: 1)),
            "SimulatorUITree": keys(SimulatorUITree(width: 1, height: 1, elements: [], app: "a")),
            "PromptNote": keys(note),
            "PromptNoteTarget": Set(keys(PromptNoteTarget.control(control))).union(keys(PromptNoteTarget.element(element))).sorted(),
            "AppControl": keys(control),
            "DeviceScreen": keys(screen),
            "SimulatorNotes": keys(SimulatorNotes(sessionID: id, tabID: tabID, notes: [note])),
            "SimulatorNotesTarget": keys(SimulatorNotesTarget(sessionID: id, tabID: tabID)),
            "SimulatorNoteAddParams": keys(SimulatorNoteAddParams(sessionID: id, tabID: tabID, udid: "U", x: 0, y: 0, control: control, text: "t")),
            "SimulatorNoteEditParams": keys(SimulatorNoteEditParams(sessionID: id, tabID: tabID, id: "n", text: "t")),
            "SimulatorNoteTarget": keys(SimulatorNoteTarget(sessionID: id, tabID: tabID, id: "n")),
            "SimulatorNoteAgentParams": keys(SimulatorNoteAgentParams(sessionID: id, tabID: tabID, agentID: agent)),
            "SimulatorNoteSendParams": keys(
                SimulatorNoteSendParams(sessionID: id, tabID: tabID, message: "m", lastViewed: agent, delivery: .now)),
        ]
    }
}
