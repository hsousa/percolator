import Foundation

/// Notes a person collects on something they look at and sends to an agent as one prompt (#1644, ADR 0069). Added in 250.
/// The same note is unsent (`BrowserNotes`, per tab; `SimulatorNotes`) and then sent (`PromptNotes`, on the message).
public struct PromptNote: Codable, Hashable, Sendable, Identifiable {
    /// The most text one note holds, in UTF-8 bytes.
    public static let maxTextBytes = 4000
    static let maxIDBytes = 64

    public var id: String
    /// The person's words.
    public var text: String
    public var target: PromptNoteTarget
    /// The page view the note was taken on.
    public var view: PageView?
    /// The simulator screen the note was taken on. Added in 252 (#1648).
    public var screen: DeviceScreen?
    /// The number of the message's attachment showing that view; nil while unsent, or without a picture.
    public var image: Int?

    public init(id: String, text: String, target: PromptNoteTarget, view: PageView? = nil, screen: DeviceScreen? = nil, image: Int? = nil) {
        self.id = id
        self.text = text
        self.target = target
        self.view = view
        self.screen = screen
        self.image = image
    }

    private enum CodingKeys: String, CodingKey { case id, text, target, view, screen, image }

    /// A target this build can't read keeps the note, without details.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        text = try container.decode(String.self, forKey: .text)
        target = ((try? container.decodeIfPresent(PromptNoteTarget.self, forKey: .target)) ?? nil) ?? .unknown("")
        view = (try? container.decodeIfPresent(PageView.self, forKey: .view)) ?? nil
        screen = (try? container.decodeIfPresent(DeviceScreen.self, forKey: .screen)) ?? nil
        image = (try? container.decodeIfPresent(Int.self, forKey: .image)) ?? nil
    }

    /// What the note adds to a queue's size (`PromptQueue.maxTotalTextBytes`), in UTF-8 bytes.
    var textBytes: Int {
        id.utf8.count + text.utf8.count + (view?.url.utf8.count ?? 0) + (screen.map { $0.udid.utf8.count + $0.name.utf8.count } ?? 0) + target.textBytes
    }
}

/// What a note is about: `{"kind": …}` plus that kind's payload under its own key. A newer kind decodes as `unknown`.
public enum PromptNoteTarget: Hashable, Sendable {
    case element(PageElement)
    /// Added in 252 (#1648).
    case control(AppControl)
    case unknown(String)

    var textBytes: Int {
        switch self {
        case .element(let element): element.textBytes
        case .control(let control): control.textBytes
        case .unknown(let kind): kind.utf8.count
        }
    }
}

extension PromptNoteTarget: Codable {
    private enum CodingKeys: String, CodingKey { case kind, element, control }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decode(String.self, forKey: .kind)
        if kind == "element", let element = try? container.decode(PageElement.self, forKey: .element) {
            self = .element(element)
        } else if kind == "control", let control = try? container.decode(AppControl.self, forKey: .control) {
            self = .control(control)
        } else {
            self = .unknown(String(kind.prefix(64)))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .element(let element):
            try container.encode("element", forKey: .kind)
            try container.encode(element, forKey: .element)
        case .control(let control):
            try container.encode("control", forKey: .kind)
            try container.encode(control, forKey: .control)
        case .unknown(let kind):
            try container.encode(kind, forKey: .kind)
        }
    }
}

/// An element of a web page. Every text is the page's: the daemon cleaned it (one line, capped), it is still untrusted.
public struct PageElement: Codable, Hashable, Sendable {
    /// One CSS selector per shadow root or frame entered; empty = the element can't be found again.
    public var selector: [String]
    public var tag: String
    public var role: String
    public var label: String
    public var text: String
    public var html: String
    /// "name: value".
    public var styles: [String]
    /// Fractions of the view; outside 0...1 when scrolled away.
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double
    /// False: hidden, or scrolled out of the view.
    public var isShown: Bool
    /// Another site's frame, noted as a whole.
    public var isForeignFrame: Bool

    public init(
        selector: [String], tag: String, role: String = "", label: String = "", text: String = "", html: String = "", styles: [String] = [],
        x: Double, y: Double, width: Double, height: Double, isShown: Bool = true, isForeignFrame: Bool = false
    ) {
        self.selector = selector
        self.tag = tag
        self.role = role
        self.label = label
        self.text = text
        self.html = html
        self.styles = styles
        self.x = x
        self.y = y
        self.width = width
        self.height = height
        self.isShown = isShown
        self.isForeignFrame = isForeignFrame
    }

    var textBytes: Int {
        (selector + styles + [tag, role, label, text, html]).reduce(0) { $0 + $1.utf8.count }
    }
}

/// The part of a page a viewer sees.
public struct PageView: Codable, Hashable, Sendable {
    /// Without user and password; "" when unknown.
    public var url: String
    /// The view's size and scroll position, CSS px.
    public var width: Double
    public var height: Double
    public var scrollX: Double
    public var scrollY: Double

    public init(url: String, width: Double, height: Double, scrollX: Double, scrollY: Double) {
        self.url = url
        self.width = width
        self.height = height
        self.scrollX = scrollX
        self.scrollY = scrollY
    }
}

/// The notes a sent message carries beside its text, which holds the same as a plain prompt (what an older peer shows).
public struct PromptNotes: Codable, Hashable, Sendable {
    /// The most notes of one tab, and of one message.
    public static let maxNotes = 20
    /// The most text the message above the notes holds, in UTF-8 bytes.
    public static let maxMessageBytes = 64 * 1024

    /// What the person wrote above the notes.
    public var message: String?
    /// Numbered from 1 in this order.
    public var notes: [PromptNote]

    public init(message: String? = nil, notes: [PromptNote]) {
        self.message = message
        self.notes = notes
    }

    private enum CodingKeys: String, CodingKey { case message, notes }

    /// Malformed notes are dropped; without a list of notes there is nothing to show.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        message = (try? container.decodeIfPresent(String.self, forKey: .message)) ?? nil
        guard let kept = container.decodeLossyList(PromptNote.self, forKey: .notes, limit: Self.maxNotes), !kept.isEmpty else {
            throw DecodingError.dataCorruptedError(forKey: .notes, in: container, debugDescription: "No notes")
        }
        notes = kept
    }

    /// The person's own words, without anything of the page: what titles and names are made from.
    public var personText: String {
        ([message].compactMap(\.self) + notes.map(\.text)).filter { !$0.isEmpty }.joined(separator: "\n")
    }

    var textBytes: Int { notes.reduce(message?.utf8.count ?? 0) { $0 + $1.textBytes } }
}

/// `browser.notes` (event and result): a tab's unsent notes, in the order added. The newest replaces the others.
public struct BrowserNotes: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    public var tabID: BrowserTabID
    public var notes: [PromptNote]

    public init(sessionID: SessionID, tabID: BrowserTabID, notes: [PromptNote]) {
        self.sessionID = sessionID
        self.tabID = tabID
        self.notes = notes
    }

    private enum CodingKeys: String, CodingKey { case sessionID, tabID, notes }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sessionID = try container.decode(SessionID.self, forKey: .sessionID)
        tabID = try container.decode(BrowserTabID.self, forKey: .tabID)
        notes = container.decodeLossyList(PromptNote.self, forKey: .notes, limit: PromptNotes.maxNotes) ?? []
    }
}

/// Which element of the page: the one at a point (`x`, `y`, fractions of the view), the one `selector` names
/// (`PageElement.selector`), or that one's parent or child (`move`; for a child the point says which).
public struct PageElementQuery: Codable, Hashable, Sendable {
    public enum Move: String, Codable, Hashable, Sendable { case parent, child }

    public var x: Double?
    public var y: Double?
    public var selector: [String]?
    public var move: Move?

    public init(x: Double? = nil, y: Double? = nil, selector: [String]? = nil, move: Move? = nil) {
        self.x = x
        self.y = y
        self.selector = selector
        self.move = move
    }
}

/// `browser.notes.lookup`. `hover`: a newer hover of the tab replaces this one (`BrowserNoteFound.superseded`).
public struct BrowserNoteLookupParams: Codable, Hashable, Sendable {
    public var tabID: BrowserTabID
    public var query: PageElementQuery
    public var hover: Bool?

    public init(tabID: BrowserTabID, query: PageElementQuery, hover: Bool? = nil) {
        self.tabID = tabID
        self.query = query
        self.hover = hover
    }
}

/// `browser.notes.lookup`'s answer.
public struct BrowserNoteFound: Codable, Hashable, Sendable {
    /// Nil when `superseded`.
    public var view: PageView?
    /// Nil: nothing there.
    public var element: PageElement?
    /// A newer hover took this one's place: not a failure.
    public var superseded: Bool?

    public init(view: PageView?, element: PageElement? = nil, superseded: Bool? = nil) {
        self.view = view
        self.element = element
        self.superseded = superseded
    }
}

/// `browser.notes.add`: the daemon looks the element up and captures the view itself; a client never sends page details.
public struct BrowserNoteAddParams: Codable, Hashable, Sendable {
    public var tabID: BrowserTabID
    public var query: PageElementQuery
    public var text: String

    public init(tabID: BrowserTabID, query: PageElementQuery, text: String) {
        self.tabID = tabID
        self.query = query
        self.text = text
    }
}

/// `browser.notes.edit`: the note's new text.
public struct BrowserNoteEditParams: Codable, Hashable, Sendable {
    public var tabID: BrowserTabID
    public var id: String
    public var text: String

    public init(tabID: BrowserTabID, id: String, text: String) {
        self.tabID = tabID
        self.id = id
        self.text = text
    }
}

/// `browser.notes.remove`.
public struct BrowserNoteTarget: Codable, Hashable, Sendable {
    public var tabID: BrowserTabID
    public var id: String

    public init(tabID: BrowserTabID, id: String) {
        self.tabID = tabID
        self.id = id
    }
}

/// `browser.notes.setAgent`: who the tab's notes go to; nil goes back to the default (`NotedTab.noteRecipient`).
public struct BrowserNoteAgentParams: Codable, Hashable, Sendable {
    public var tabID: BrowserTabID
    public var agentID: AgentID?

    public init(tabID: BrowserTabID, agentID: AgentID?) {
        self.tabID = tabID
        self.agentID = agentID
    }
}

/// `browser.notes.send`: every note of the tab as one prompt to its recipient (`NotedTab.noteRecipient`).
public struct BrowserNoteSendParams: Codable, Hashable, Sendable {
    public var tabID: BrowserTabID
    public var message: String?
    /// The agent the person last viewed: used only when the tab has no recipient of its own.
    public var lastViewed: AgentID?
    /// As `AgentPromptParams.delivery`.
    public var delivery: PromptDelivery?

    public init(tabID: BrowserTabID, message: String? = nil, lastViewed: AgentID? = nil, delivery: PromptDelivery? = nil) {
        self.tabID = tabID
        self.message = message
        self.lastViewed = lastViewed
        self.delivery = delivery
    }

    private enum CodingKeys: String, CodingKey { case tabID, message, lastViewed, delivery }

    /// An unknown `delivery` reads as nil, so the message queues instead of failing the request.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        tabID = try container.decode(BrowserTabID.self, forKey: .tabID)
        message = try container.decodeIfPresent(String.self, forKey: .message)
        lastViewed = try container.decodeIfPresent(AgentID.self, forKey: .lastViewed)
        delivery = (try? container.decodeIfPresent(PromptDelivery.self, forKey: .delivery)) ?? nil
    }
}
