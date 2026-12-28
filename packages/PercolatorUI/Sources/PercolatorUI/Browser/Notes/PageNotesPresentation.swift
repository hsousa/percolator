import CoreGraphics
import Foundation
import PercolatorClient
import PercolatorProtocol

/// Where a page's fractions lie in the view that shows it (#1646). `display`: the whole page view (a zoomed video reaches
/// past its pane); `clip`: the part of the pane that shows it.
public struct PageNotesGeometry: Equatable, Sendable {
    public static let pinSide: CGFloat = 22
    static let editorWidth: CGFloat = 280
    static let gap: CGFloat = 8

    public let display: CGRect
    public let clip: CGRect

    public init(display: CGRect, clip: CGRect) {
        self.display = display
        self.clip = clip
    }

    /// The page fills its pane.
    public init(filling size: CGSize) {
        self.init(display: CGRect(origin: .zero, size: size), clip: CGRect(origin: .zero, size: size))
    }

    /// The element's frame, cut to what shows; nil when nothing of it does.
    func frame(of element: PageElement) -> CGRect? {
        guard element.isShown, display.width > 0, display.height > 0 else { return nil }
        let frame = CGRect(
            x: display.minX + element.x * display.width, y: display.minY + element.y * display.height,
            width: element.width * display.width, height: element.height * display.height)
        let shown = frame.intersection(clip)
        return shown.isNull || (shown.isEmpty && !clip.contains(shown.origin)) ? nil : shown
    }

    /// The centre of a note's pin: the element's top left corner, whole inside the pane.
    func pin(on element: PageElement) -> CGPoint? {
        guard let frame = frame(of: element) else { return nil }
        let area = clip.insetBy(dx: min(Self.pinSide, clip.width) / 2, dy: min(Self.pinSide, clip.height) / 2)
        return CGPoint(x: min(max(frame.minX, area.minX), area.maxX), y: min(max(frame.minY, area.minY), area.maxY))
    }

    /// The top left corner of an editor `height` tall: under its pin, over it when there is no room above the composer
    /// (`composerHeight`); without a pin, in the middle just over the composer.
    func editorOrigin(pin: CGPoint?, height: CGFloat, composerHeight: CGFloat) -> CGPoint {
        let bottom = clip.maxY - composerHeight - Self.gap
        let lowest = max(clip.minY + Self.gap, bottom - height)
        let widest = max(clip.minX + Self.gap, clip.maxX - Self.gap - Self.editorWidth)
        guard let pin else { return CGPoint(x: min(max(clip.midX - Self.editorWidth / 2, clip.minX + Self.gap), widest), y: lowest) }
        let x = min(max(pin.x - Self.pinSide / 2, clip.minX + Self.gap), widest)
        let below = pin.y + Self.pinSide / 2 + Self.gap
        let above = pin.y - Self.pinSide / 2 - Self.gap - height
        if below + height <= bottom { return CGPoint(x: x, y: below) }
        return CGPoint(x: x, y: above >= clip.minY + Self.gap ? above : lowest)
    }

    /// How far the page's view moves up so `element` clears what covers the view from `top` down (iOS: the note's editor
    /// over the keyboard). A taller one keeps its top.
    public func lift(showing element: PageElement?, above top: CGFloat) -> CGFloat {
        guard let frame = element.flatMap(frame(of:)) else { return 0 }
        return max(0, min(frame.maxY + Self.gap - top, frame.minY - Self.gap))
    }
}

/// How a pane of an iOS window lays notes mode out (#1647): by its own width, whatever the device.
public enum PageNotesLayout: Equatable, Sendable {
    /// The note is written in the composer's place, over the keyboard.
    case docked
    /// The note is written beside its pin, as on the Mac.
    case floating

    static let composerWidth: CGFloat = 560

    public init(paneWidth: CGFloat) { self = paneWidth >= Self.composerWidth ? .floating : .docked }
}

/// One unsent note as its chip and pin show it. Everything but the text is the page's: plain text only.
struct PageNoteItem: Equatable, Sendable, Identifiable {
    let id: String
    /// From 1, over every page: what the agent reads.
    let number: Int
    let text: String
    /// What it is on ("Button “Sign up”").
    let name: String
    let isOnShownPage: Bool

    @MainActor static func items(of model: BrowserNotesModel) -> [PageNoteItem] {
        items(model.notes, onShownPage: Set(model.pageNotes.map(\.id)))
    }

    static func items(_ notes: [PromptNote], onShownPage: Set<String>) -> [PageNoteItem] {
        notes.enumerated().map { index, note in
            PageNoteItem(
                id: note.id, number: index + 1, text: note.text.trimmingCharacters(in: .whitespacesAndNewlines),
                name: PromptNotesCard.name(of: note.target) ?? String(localized: "Element", bundle: #bundle), isOnShownPage: onShownPage.contains(note.id))
        }
    }

    /// The chip's words: the person's own, else what the note is on.
    var title: String { text.isEmpty ? name : text }

    var accessibilityLabel: String {
        var label = String(localized: "Note \(number)", bundle: #bundle) + ", " + name
        if !text.isEmpty { label += ": " + text }
        return isOnShownPage ? label : label + ". " + String(localized: "On another page", bundle: #bundle)
    }
}

/// An agent the notes can go to, with what it is doing.
struct PageNotesAgent: Equatable, Sendable, Identifiable {
    let id: AgentID
    let name: String
    let glyph: SidebarModel.GlyphState
    /// "Working"; nil while it does nothing.
    let state: String?
    /// The notes would go into its running turn: ⌥Return sends them after it instead.
    let deliversNow: Bool

    static func agents(in session: Session, providers: [ProviderInfo], now: Date = Date()) -> [PageNotesAgent] {
        session.agents.map { agent in
            let glyph = SidebarModel.glyph(of: agent, now: now)
            return PageNotesAgent(
                id: agent.id, name: TabPresentation(surface: .agent(agent.id), session: session, providers: providers, now: now).title,
                glyph: glyph, state: glyph == .idle ? nil : String(localized: StatusGlyphStyle(state: glyph).label),
                deliversNow: AgentSurfaceRules.deliversNow(
                    AgentActivity(agent: agent.id, in: session), pendingRequests: agent.pendingRequest == nil ? 0 : 1))
        }
    }

    /// One agent needs no choice, unless the notes would go nowhere.
    static func showsPicker(_ agents: [PageNotesAgent], recipient: AgentID?) -> Bool { agents.count > 1 || recipient == nil }
}

/// Notes mode as a tab's toolbar, its menu and the command offer it.
public enum PageNotesOffer: Hashable, Sendable {
    /// The tab shows no page to put notes on.
    case unavailable
    case open
    case close

    /// Nil: this daemon keeps no page notes, so nothing offers them.
    public init?(tab: BrowserTab?, isSupported: Bool, isActive: Bool) {
        guard isSupported, let tab else { return nil }
        self = isActive ? .close : tab.url.isEmpty ? .unavailable : .open
    }

    public var title: String {
        self == .close ? String(localized: "Close Page Notes", bundle: #bundle) : String(localized: "Add Notes to Page", bundle: #bundle)
    }

    public var isEnabled: Bool { self != .unavailable }

    /// Whether the iOS address bar shows the button beside its menu item: with room for it, or with notes not sent yet.
    public func showsInBar(count: Int, layout: PageNotesLayout) -> Bool { count > 0 || layout == .floating }

    /// The toolbar button's label: with the notes not sent yet.
    public func accessibilityLabel(count: Int) -> String {
        guard count > 0 else { return title }
        return title + ", " + (count == 1 ? String(localized: "1 unsent note", bundle: #bundle) : String(localized: "\(count) unsent notes", bundle: #bundle))
    }
}
