import CoreGraphics
import Foundation
import PercolatorClient
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// Notes on the controls of an app in a simulator tab (#1648): where they lie on the drawn device, a finger's taps and drags,
/// their names and what offers them.
@Suite(.timeLimit(.minutes(1))) struct SimulatorNotesTests {
    static let host = HostID(rawValue: "h")
    static let area = CGSize(width: 700, height: 500)

    static func control(_ x: Double, _ y: Double, _ width: Double = 0.2, _ height: Double = 0.1) -> PromptNoteTarget {
        .control(AppControl(app: "Shop", role: "Button", label: "Buy", identifier: "buy", x: x, y: y, width: width, height: height))
    }

    static func hitMap(degrees: Int = 0, zoom: SimulatorZoom = .fit, bend: Double? = nil) -> SimulatorHitMap {
        let upright = SimulatorFrameLayout.unframed(available: CGSize(width: 200, height: 400))
        let group = SimulatorDeviceGroup(upright: upright, degrees: degrees, available: area)
        let fold = bend.flatMap { bend in
            SimulatorFold.Geometry(upright, degrees: degrees).map { SimulatorHitMap.Fold(geometry: $0, bend: bend) }
        }
        return SimulatorHitMap(group: group, zoom: zoom, area: area, fold: fold)
    }

    // MARK: Placement

    /// What a click takes at a pane point is drawn around that point: turned, zoomed and bent.
    @Test(arguments: [0, 90, 180, 270], [nil, 40.0])
    func aControlIsDrawnWhereAClickTakesIt(degrees: Int, bend: Double?) throws {
        for zoom in [SimulatorZoom.fit, SimulatorZoom(scale: 2, offset: CGSize(width: 30, height: -20))] {
            let map = Self.hitMap(degrees: degrees, zoom: zoom, bend: bend)
            for point in [CGPoint(x: 0.2, y: 0.3), CGPoint(x: 0.7, y: 0.8)] {
                let drawn = try #require(map.drawnRect(of: CGRect(origin: point, size: .zero)))
                let back = try #require(map.devicePoint(drawn.origin, clamping: true))
                #expect(abs(back.x - point.x) < 1e-6 && abs(back.y - point.y) < 1e-6, "\(degrees) \(String(describing: bend)): \(back)")
            }
        }
    }

    @Test func aFlatDevicePlacesByItsWholeScreen() throws {
        let map = Self.hitMap(degrees: 90, zoom: SimulatorZoom(scale: 1.5, offset: .zero))
        let geometry = PageNotesGeometry(map)
        let frame = try #require(geometry.frame(of: Self.control(0.4, 0.4)))
        let drawn = try #require(map.drawnRect(of: CGRect(x: 0.4, y: 0.4, width: 0.2, height: 0.1)))
        for (one, other) in [(frame.minX, drawn.minX), (frame.minY, drawn.minY), (frame.width, drawn.width), (frame.height, drawn.height)] {
            #expect(abs(one - other) < 1e-6)
        }
    }

    /// A narrow phone in a wide pane: the pin stays on the screen, the editor uses the pane.
    @Test func theEditorUsesThePaneAndPinsTheScreen() throws {
        let geometry = PageNotesGeometry(Self.hitMap())
        let pin = try #require(geometry.pin(on: Self.control(0.99, 0.5)))
        #expect(geometry.clip.contains(pin))
        let editor = geometry.editorOrigin(pin: pin, height: 90, composerHeight: 0)
        #expect(editor.x + PageNotesGeometry.editorWidth > geometry.clip.maxX)
        #expect(editor.x + PageNotesGeometry.editorWidth <= Self.area.width)
    }

    @Test func aSpotHasAPinButNoSize() throws {
        let geometry = PageNotesGeometry(Self.hitMap())
        let spot = PromptNoteTarget.control(.spot(x: 0.5, y: 0.5))
        #expect(try #require(geometry.frame(of: spot)).size == .zero)
        #expect(geometry.pin(on: spot) == CGPoint(x: 350, y: 250))
        #expect(geometry.frame(of: .unknown("hologram")) == nil)
    }

    // MARK: Touch

    @Test @MainActor func aTapPicksAndADragIsTheDevices() {
        var touch = SimulatorNotesTouch()
        touch.size = CGSize(width: 200, height: 400)
        let start = CGPoint(x: 0.5, y: 0.5), near = CGPoint(x: 0.51, y: 0.51), far = CGPoint(x: 0.5, y: 0.3), end = CGPoint(x: 0.5, y: 0.2)
        #expect(touch.pointer(.down, at: start).isEmpty)
        #expect(touch.pointer(.move, at: near).isEmpty, "a finger wanders")
        #expect(touch.pointer(.up, at: near) == [.pick(start)])

        _ = touch.pointer(.down, at: start)
        #expect(touch.pointer(.move, at: far) == [.touch(.down, start), .touch(.move, far)])
        #expect(touch.pointer(.move, at: end) == [.touch(.move, end)])
        #expect(touch.pointer(.up, at: end) == [.touch(.up, end)])
        #expect(touch.pointer(.up, at: end).isEmpty)
    }

    /// A second finger zooms: nothing is picked, and the device never keeps a finger down.
    @Test @MainActor func aPinchEndsWhatWasOpen() {
        var touch = SimulatorNotesTouch()
        touch.size = CGSize(width: 200, height: 400)
        let start = CGPoint(x: 0.5, y: 0.5), far = CGPoint(x: 0.5, y: 0.3)
        _ = touch.pointer(.down, at: start)
        #expect(touch.pointer(.cancel, at: start).isEmpty)
        _ = touch.pointer(.down, at: start)
        _ = touch.pointer(.move, at: far)
        #expect(touch.pointer(.cancel, at: far) == [.touch(.up, far)])
    }

    // MARK: Names

    @Test func controlsAreNamedByTypeAndLabel() {
        #expect(PromptNotesCard.name(of: Self.control(0, 0)) == "Button “Buy”")
        let unlabelled = AppControl(role: "Cell", identifier: "row-1", x: 0, y: 0, width: 1, height: 1)
        #expect(PromptNotesCard.name(of: .control(unlabelled)) == "Cell “row-1”")
        #expect(PromptNotesCard.name(of: .control(AppControl(role: "", x: 0, y: 0, width: 1, height: 1))) == "Control")
        #expect(PromptNotesCard.name(of: .control(.spot(x: 0, y: 0))) == "Spot on the screen")
    }

    /// The app's words are plain text: one that looks like an address stays whole.
    @Test func theCardGroupsNotesByAppAndDevice() {
        let screen = DeviceScreen(udid: "u", name: "iPhone 17 Pro", width: 402, height: 874)
        var web = PromptNote(id: "c", text: "Three", target: .control(.spot(x: 0, y: 0, app: "https://a.test/")))
        web.screen = screen
        var notes = ["a", "b"].map { PromptNote(id: $0, text: $0, target: Self.control(0, 0)) }
        for index in notes.indices { notes[index].screen = screen }
        let card = PromptNotesCard(PromptNotes(message: nil, notes: notes + [web]), pictures: [])
        #expect(card.sections.map(\.title) == ["Shop · iPhone 17 Pro", "https://a.test/ · iPhone 17 Pro"])
        #expect(card.sections.map(\.notes.count) == [2, 1])
        #expect(card.notes[0].details.map(\.name) == ["Type", "Label", "Identifier"])
        #expect(card.notes[2].details.isEmpty)
        #expect(card.copyText.hasPrefix("Shop · iPhone 17 Pro\n1. a (Button “Buy”)"))
    }

    @Test func aNoteOfAnotherDeviceSaysSo() {
        let note = PromptNote(id: "a", text: "Bigger", target: Self.control(0, 0))
        #expect(PageNoteItem.items([note], here: [], isOnApp: true)[0].accessibilityLabel == "Note 1, Button “Buy”: Bigger. On another device")
        #expect(PageNoteItem.items([note], here: ["a"], isOnApp: true)[0].accessibilityLabel == "Note 1, Button “Buy”: Bigger")
    }

    // MARK: Offer

    @Test func theOfferFollowsTheTabAndTheDaemon() {
        let empty = SimulatorTab(id: SimulatorTabID(host: Self.host, local: "d"))
        var tab = empty
        tab.udid = "u"
        #expect(PageNotesOffer(tab: tab, isSupported: false, isActive: false) == nil, "an older daemon")
        #expect(PageNotesOffer(tab: nil as SimulatorTab?, isSupported: true, isActive: false) == nil)
        #expect(PageNotesOffer(tab: empty, isSupported: true, isActive: false)?.isEnabled == false)
        #expect(PageNotesOffer(tab: tab, isSupported: true, isActive: false)?.title == "Add Notes to Simulator")
        #expect(PageNotesOffer(tab: tab, isSupported: true, isActive: true)?.title == "Close Simulator Notes")
        var left = empty
        left.noteCount = 1
        #expect(PageNotesOffer(tab: left, isSupported: true, isActive: false)?.isEnabled == true, "unsent notes stay in reach")
    }

    @Test func theIOSBarHasTheButtonWithRoomOrUnsentNotes() {
        let make = { (width: Double, count: Int, full: Bool) in
            SimulatorPaneBarModel.make(
                state: .make(device: nil, state: nil, attached: false), zoom: .make(zoom: .fit, enabled: false), paneWidth: width, fullScreen: full,
                notes: SimulatorNotesItem(offer: .open(.simulator), count: count))
        }
        let hasRow = { (bar: SimulatorPaneBarModel) in bar.more.contains(.notes(.open(.simulator))) }
        #expect(make(402, 0, false).notes == nil && hasRow(make(402, 0, false)))
        #expect(make(402, 2, false).notes?.count == 2)
        #expect(make(340, 2, false).notes == nil && hasRow(make(340, 2, false)), "too narrow: the menu has it")
        #expect(make(1000, 0, false).notes != nil)
        #expect(make(1000, 2, true).notes == nil && !hasRow(make(1000, 2, true)), "none in full screen")
        #expect(make(402, 0, false).moreEnabled)
    }

    @Test func theZoomMenuGivesWayToTheOtherButtons() {
        let one = SimulatorToolbarLayout.zoomBesideButtonMinWidth, two = one + SimulatorToolbarLayout.buttonWidth
        #expect(SimulatorToolbarLayout.showsZoom(width: one, besideSound: false, besideNotes: true))
        #expect(!SimulatorToolbarLayout.showsZoom(width: one, besideSound: true, besideNotes: true))
        #expect(SimulatorToolbarLayout.showsZoom(width: two, besideSound: true, besideNotes: true))
        // The notes button comes only where both fit, or once it is needed.
        #expect(SimulatorToolbarLayout.showsNotes(width: one, besideSound: false, inUse: false))
        #expect(!SimulatorToolbarLayout.showsNotes(width: one - 1, besideSound: false, inUse: false))
        #expect(!SimulatorToolbarLayout.showsNotes(width: one, besideSound: true, inUse: false))
        #expect(SimulatorToolbarLayout.showsNotes(width: 200, besideSound: true, inUse: true))
    }
}
