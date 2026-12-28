import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// Notes mode of a simulator tab (#1648) as its surface needs it. The host counts the tab as shown (`TabNotesModel.setShown`);
/// on iOS it also draws `PageNotesPanel` under the device.
@MainActor public struct SimulatorSurfaceNotes {
    /// The coordinate space `panelTop` is in, around the surface.
    public nonisolated static let space = "simulator-tab"

    let model: TabNotesModel
    let tab: SimulatorTabID
    let store: DaemonStore
    let lastViewed: @MainActor (Session) -> AgentID?
    let showAgent: @MainActor (AgentID) -> Void
    @Binding var focus: PageNotesFocus
    let layout: PageNotesLayout
    let panelTop: CGFloat
    let panelHeight: CGFloat

    /// `panelTop`, `panelHeight` (iOS): where the panel starts, and what the device leaves free for it.
    public init(
        model: TabNotesModel, tab: SimulatorTabID, store: DaemonStore, lastViewed: @escaping @MainActor (Session) -> AgentID?,
        showAgent: @escaping @MainActor (AgentID) -> Void, focus: Binding<PageNotesFocus>, layout: PageNotesLayout = .floating,
        panelTop: CGFloat = .infinity, panelHeight: CGFloat = 0
    ) {
        self.model = model
        self.tab = tab
        self.store = store
        self.lastViewed = lastViewed
        self.showAgent = showAgent
        _focus = focus
        self.layout = layout
        self.panelTop = panelTop
        self.panelHeight = panelHeight
    }

    var session: Session? { store.session(model.sessionID) }
    private var record: SimulatorTab? { session?.simulatorTabs?.first { $0.id == tab } }

    /// What the bars show; nil: this host's daemon keeps no simulator notes.
    var item: SimulatorNotesItem? {
        let record = record
        return PageNotesOffer(tab: record, isSupported: store.supportsSimulatorNotes, isActive: model.isActive)
            .map { SimulatorNotesItem(offer: $0, count: record?.noteCount ?? 0) }
    }
}

struct SimulatorNotesItem: Equatable, Sendable {
    var offer: PageNotesOffer
    /// Notes not sent yet.
    var count: Int
}

/// The Mac toolbar's button.
struct SimulatorNotesButton: View {
    let notes: SimulatorSurfaceNotes

    var body: some View {
        if let item = notes.item {
            PageNotesButton(model: notes.model, count: item.count, offer: item.offer, id: "simulator-notes-button")
                .frame(minWidth: 28, minHeight: 28)
        }
    }
}

/// What became of the notes, under the Mac toolbar.
struct SimulatorNotesNotice: View {
    let notes: SimulatorSurfaceNotes

    var body: some View {
        if let session = notes.session {
            NoticeStack(
                [notes.model.notice(in: session, providers: notes.store.providers, show: notes.showAgent)].compactMap(\.self),
                insets: EdgeInsets(top: 0, leading: Spacing.m, bottom: Spacing.s, trailing: Spacing.m), scope: notes.tab)
        }
    }
}

/// The highlight, pins and open note over the drawn device. A leaf: pins never re-run the surface.
struct SimulatorNotesMarks: View {
    let notes: SimulatorSurfaceNotes
    let hitMap: SimulatorHitMap
    /// `panelTop` in the area's coordinates.
    let panelTop: CGFloat
    /// The device turns, folds or lights another screen: nothing lies where it will.
    let isSettling: Bool

    var body: some View {
        if notes.model.isActive {
            PageNotesMarks(model: notes.model, geometry: PageNotesGeometry(hitMap), layout: notes.layout, panelTop: panelTop)
                .opacity(isSettling ? 0 : 1)
        }
    }

    /// How far the device moves up while a note on something under the panel is written.
    static func lift(_ notes: SimulatorSurfaceNotes, hitMap: SimulatorHitMap, panelTop: CGFloat) -> CGFloat {
        guard notes.model.isActive, notes.layout == .docked, let open = notes.model.editing?.id else { return 0 }
        return PageNotesGeometry(hitMap).lift(showing: notes.model.pins[open], above: panelTop)
    }
}

/// The open note while the device shows no picture (off, booting, reconnecting): no pin to lie beside, but still to read and
/// write.
struct SimulatorNoteWithoutPicture: View {
    let notes: SimulatorSurfaceNotes

    var body: some View {
        GeometryReader { area in
            if notes.model.isActive, notes.layout == .floating, let open = notes.model.editing?.id,
               let item = PageNoteItem.items(of: notes.model).first(where: { $0.id == open }) {
                let covered = max(0, area.frame(in: .named(SimulatorSurfaceNotes.space)).maxY - notes.panelTop)
                PageNoteEditor(model: notes.model, item: item)
                    .id(open)
                    .frame(width: PageNotesGeometry.editorWidth)
                    .padding(.bottom, covered + PageNotesGeometry.gap)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            }
        }
    }
}

#if os(macOS)
/// The notes' composer in the bottom bar's place (Mac).
struct SimulatorNotesBar: View {
    let notes: SimulatorSurfaceNotes
    let width: Double
    @State private var messageFocused = false

    var body: some View {
        if let session = notes.session {
            PageNotesComposer(
                model: notes.model, items: PageNoteItem.items(of: notes.model),
                agents: PageNotesAgent.agents(in: session, providers: notes.store.providers), lastViewed: notes.lastViewed(session),
                layout: PageNotesLayout(paneWidth: width), focused: $messageFocused)
                .frame(maxWidth: PageNotesLayout.composerWidth)
                .onChange(of: notes.model.editing == nil) { _, closed in
                    if closed, notes.model.isActive, !messageFocused { notes.focus.page += 1 }
                }
                .onChange(of: notes.focus.message) { messageFocused = true }
        }
    }
}
#endif

/// One finger over a device while notes mode is on (#1648), from `TouchGestureTracker`'s phases: a tap picks, a drag is the
/// device's, from where the finger went down. Pure; points are normalised.
struct SimulatorNotesTouch: Equatable {
    enum Output: Equatable {
        case touch(SimulatorTouch.Phase, CGPoint)
        case pick(CGPoint)
    }

    private enum Mode: Equatable {
        case idle
        case pending(CGPoint)
        case dragging(CGPoint)
    }

    /// The screen as drawn, in view points.
    var size: CGSize = .zero
    private var mode = Mode.idle

    mutating func pointer(_ phase: TouchGestureTracker.Phase, at point: CGPoint) -> [Output] {
        switch (phase, mode) {
        case (.down, _):
            defer { mode = .pending(point) }
            return end()
        case let (.move, .pending(start)):
            guard hypot((point.x - start.x) * size.width, (point.y - start.y) * size.height) >= BrowserTouchInput.slop else { return [] }
            mode = .dragging(point)
            return [.touch(.down, start), .touch(.move, point)]
        case (.move, .dragging):
            mode = .dragging(point)
            return [.touch(.move, point)]
        case let (.up, .pending(start)):
            mode = .idle
            return [.pick(start)]
        case (.up, .dragging):
            mode = .idle
            return [.touch(.up, point)]
        case (.cancel, _): return end()
        case (.move, .idle), (.up, .idle): return []
        }
    }

    /// An open drag lifts where it was; nothing is picked.
    private mutating func end() -> [Output] {
        defer { mode = .idle }
        if case .dragging(let last) = mode { return [.touch(.up, last)] }
        return []
    }
}
