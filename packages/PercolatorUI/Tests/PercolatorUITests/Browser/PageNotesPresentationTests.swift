import CoreGraphics
import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct PageNotesPresentationTests {
    static let host = HostID(rawValue: "h")
    static func agent(_ local: String) -> AgentID { AgentID(host: host, local: local) }

    private func element(_ x: Double, _ y: Double, _ width: Double = 0.2, _ height: Double = 0.1, shown: Bool = true) -> PromptNoteTarget {
        .element(PageElement(selector: ["#a"], tag: "button", role: "button", label: "Sign up", x: x, y: y, width: width, height: height, isShown: shown))
    }

    private func note(_ id: String, _ text: String = "") -> PromptNote { PromptNote(id: id, text: text, target: element(0, 0)) }

    // MARK: Placement

    @Test func framesMapOntoTheViewAndAreCutToWhatShows() {
        let page = PageNotesGeometry(filling: CGSize(width: 1000, height: 500))
        #expect(page.frame(of: element(0.1, 0.2)) == CGRect(x: 100, y: 100, width: 200, height: 50))
        #expect(page.frame(of: element(-0.1, 0.2)) == CGRect(x: 0, y: 100, width: 100, height: 50))
        #expect(page.frame(of: element(1.2, 0.2)) == nil)
        #expect(page.frame(of: element(0.1, 0.2, shown: false)) == nil)
    }

    /// A zoomed video reaches past its pane, which starts after its letterbox.
    @Test func aZoomedVideoPlacesByItsWholePicture() {
        let video = PageNotesGeometry(display: CGRect(x: -500, y: 0, width: 2000, height: 1000), clip: CGRect(x: 0, y: 100, width: 1000, height: 400))
        #expect(video.frame(of: element(0.5, 0.2)) == CGRect(x: 500, y: 200, width: 400, height: 100))
        #expect(video.frame(of: element(0.0, 0.2)) == nil)
    }

    @Test func pinsStayWhollyInside() throws {
        let page = PageNotesGeometry(filling: CGSize(width: 1000, height: 500))
        let half = PageNotesGeometry.pinSide / 2
        #expect(page.pin(on: element(0, 0)) == CGPoint(x: half, y: half))
        #expect(page.pin(on: element(0.5, 0.5)) == CGPoint(x: 500, y: 250))
        #expect(page.pin(on: element(0.999, 0.999)) == CGPoint(x: 1000 - half, y: 500 - half))
        #expect(page.pin(on: element(0, 1.5)) == nil)
    }

    @Test func theEditorGoesUnderItsPinElseOverItElseOverTheComposer() {
        let page = PageNotesGeometry(filling: CGSize(width: 1000, height: 500))
        let below = page.editorOrigin(pin: CGPoint(x: 300, y: 100), height: 90, composerHeight: 80)
        #expect(below.y > 100)
        let above = page.editorOrigin(pin: CGPoint(x: 300, y: 400), height: 90, composerHeight: 80)
        #expect(above.y + 90 < 400)
        let right = page.editorOrigin(pin: CGPoint(x: 990, y: 100), height: 90, composerHeight: 80)
        #expect(right.x + PageNotesGeometry.editorWidth <= 1000)
        let alone = page.editorOrigin(pin: nil, height: 90, composerHeight: 80)
        #expect(alone == CGPoint(x: 500 - PageNotesGeometry.editorWidth / 2, y: 500 - 80 - PageNotesGeometry.gap - 90))
        // No room either way: over the composer, never above the pane.
        let small = PageNotesGeometry(filling: CGSize(width: 200, height: 120))
        #expect(small.editorOrigin(pin: CGPoint(x: 50, y: 60), height: 90, composerHeight: 80) == CGPoint(x: 8, y: 8))
    }

    /// iOS: the page moves up just enough for the element to clear the editor over the keyboard.
    @Test func thePageLiftsOnlyWhatTheEditorCovers() {
        let page = PageNotesGeometry(filling: CGSize(width: 1000, height: 500))
        let gap = PageNotesGeometry.gap
        #expect(page.lift(showing: element(0.1, 0.2), above: 300) == 0, "clear of it")
        #expect(page.lift(showing: element(0.1, 0.8), above: 300) == 450 + gap - 300)
        #expect(page.lift(showing: element(0.1, 0.2, 0.2, 0.8), above: 300) == 100 - gap, "a tall one keeps its top")
        #expect(page.lift(showing: element(0.1, 0, 0.2, 1), above: 300) == 0, "never down")
        #expect(page.lift(showing: element(0.1, 0.8, shown: false), above: 300) == 0)
        #expect(page.lift(showing: nil, above: 300) == 0)
        #expect(page.lift(showing: element(0.1, 0.8), above: .infinity) == 0, "the panel isn't placed yet")
    }

    @Test func thePanesOwnWidthDecidesTheLayout() {
        #expect(PageNotesLayout(paneWidth: 402) == .docked)
        #expect(PageNotesLayout(paneWidth: PageNotesLayout.composerWidth - 1) == .docked, "half an iPad")
        #expect(PageNotesLayout(paneWidth: PageNotesLayout.composerWidth) == .floating)
        #expect(PageNotesLayout(paneWidth: 0) == .docked, "not measured yet")
    }

    @Test func theAddressBarShowsTheButtonWithRoomOrWithUnsentNotes() {
        #expect(!PageNotesOffer.open(.page).showsInBar(count: 0, layout: .docked))
        #expect(PageNotesOffer.open(.page).showsInBar(count: 1, layout: .docked))
        #expect(PageNotesOffer.open(.page).showsInBar(count: 0, layout: .floating))
    }

    // MARK: Notes and agents

    @Test func notesAreNumberedOverEveryPage() {
        let items = PageNoteItem.items([note("a", " Bigger \n"), note("b"), PromptNote(id: "c", text: "", target: .unknown("x"))], here: ["b"])
        #expect(items.map(\.number) == [1, 2, 3])
        #expect(items.map(\.title) == ["Bigger", "Button “Sign up”", "Element"])
        #expect(items[0].accessibilityLabel == "Note 1, Button “Sign up”: Bigger. On another page")
        #expect(items[1].accessibilityLabel == "Note 2, Button “Sign up”")
    }

    @Test func agentsShowWhatTheyDo() {
        let created = Date(timeIntervalSince1970: 0)
        var working = Agent(id: Self.agent("a"), conversationID: nil, previousConversationIDs: [], turn: .running)
        working.name = "Fixer"
        let resting = Agent(id: Self.agent("b"), conversationID: nil, previousConversationIDs: [])
        let session = Session(
            id: SessionID(host: Self.host, local: "s"), projectID: ProjectID(host: Self.host, local: "p"), name: "n", workspace: .root,
            status: .running, agents: [working, resting], createdAt: created, lastActivityAt: created)
        let agents = PageNotesAgent.agents(in: session, providers: [], now: created)
        #expect(agents.map(\.name) == ["Fixer", "Agent"])
        #expect(agents.map(\.glyph) == [.working, .idle])
        #expect(agents[0].state != nil && agents[1].state == nil)
        #expect(!agents[1].deliversNow)
        #expect(PageNotesAgent.showsPicker(agents, recipient: working.id))
        #expect(!PageNotesAgent.showsPicker([agents[0]], recipient: working.id))
        #expect(PageNotesAgent.showsPicker([agents[0]], recipient: nil), "the picked agent closed")
    }

    // MARK: Offer

    @Test func theOfferFollowsTheTabAndTheDaemon() {
        let blank = BrowserTab(id: BrowserTabID(host: Self.host, local: "b"), url: "")
        var page = blank
        page.url = "https://a.test/"
        #expect(PageNotesOffer(tab: page, isSupported: false, isActive: false) == nil, "an older daemon")
        #expect(PageNotesOffer(tab: nil as BrowserTab?, isSupported: true, isActive: false) == nil)
        #expect(PageNotesOffer(tab: blank, isSupported: true, isActive: false)?.isEnabled == false)
        #expect(PageNotesOffer(tab: page, isSupported: true, isActive: false) == .open(.page))
        #expect(PageNotesOffer(tab: page, isSupported: true, isActive: true) == .close(.page))
        #expect(PageNotesOffer.open(.page).accessibilityLabel(count: 0) == "Add Notes to Page")
        #expect(PageNotesOffer.open(.page).accessibilityLabel(count: 1) == "Add Notes to Page, 1 unsent note")
        #expect(PageNotesOffer.open(.page).accessibilityLabel(count: 2) == "Add Notes to Page, 2 unsent notes")
    }

    @Test func theCommandFollowsTheOffer() throws {
        let command = try #require(AppCommandRegistry.builtIn.command("toggle-page-notes"))
        var context = CommandContext(hasWindow: true, hasSession: true, browserFocused: true)
        let listed = { AppCommandRegistry.builtIn.menu(.session, in: context).joined().contains { $0.id == command.id } }
        #expect(!command.isAvailable(in: context) && !listed())
        context.pageNotes = .unavailable(.page)
        #expect(!command.isAvailable(in: context))
        context.pageNotes = .open(.page)
        #expect(command.isAvailable(in: context) && listed() && command.title(context) == "Add Notes to Page")
        context.pageNotes = .close(.page)
        #expect(command.title(context) == "Close Page Notes")
        #expect(command.shortcut == nil && command.inPalette)
    }

    // MARK: Notices

    @Test func theNoticesSayWhatBecameOfTheNotes() {
        let sent = TabNotesModel.Outcome.sent(to: Self.agent("a"))
        #expect(sent.card(agent: "Fixer").title == "Notes sent to Fixer.")
        let alone = sent.card(agent: nil)
        #expect(alone.title == "Notes sent to the agent." && alone.severity == .info && alone.isEvent)
        #expect(alone.actions.map(\.id) == [TabNotesModel.Outcome.show])
        let failed = TabNotesModel.Outcome.failed(ProtocolError(code: .invalidRequest, message: "No")).card(agent: nil)
        #expect(failed.severity == .error && failed.actions.isEmpty && failed.kind == .browserNotes)
        #expect(TabNotesModel.Outcome.full.card(agent: nil).title.contains("\(PromptNotes.maxNotes)"))
    }
}
