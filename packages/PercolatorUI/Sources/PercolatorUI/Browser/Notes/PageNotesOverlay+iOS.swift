#if os(iOS)
import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// Notes mode over a browser tab's page on iOS (#1647): the element taken, the pins and, in a wide pane, the open note
/// beside its pin. Catches nothing in its empty parts: the page's touch view reports taps, pointer and keys to `model`.
public struct PageNotesMarks: View {
    private let model: BrowserNotesModel
    private let geometry: PageNotesGeometry
    private let layout: PageNotesLayout
    private let panelTop: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// `panelTop`: where `PageNotesPanel` starts, in the page view's coordinates.
    public init(model: BrowserNotesModel, geometry: PageNotesGeometry, layout: PageNotesLayout, panelTop: CGFloat) {
        self.model = model
        self.geometry = geometry
        self.layout = layout
        self.panelTop = panelTop
    }

    public var body: some View {
        let items = PageNoteItem.items(of: model)
        ZStack(alignment: .topLeading) {
            Color.clear.allowsHitTesting(false)
            PageNotesHighlight(model: model, geometry: geometry)
            PageNotesPins(model: model, items: items, geometry: geometry)
            if layout == .floating, let editing = model.editing, let item = items.first(where: { $0.id == editing.id }) {
                PageNoteEditorPlacement(
                    model: model, item: item, geometry: geometry, composerHeight: max(0, geometry.clip.maxY - panelTop))
                    .id(editing.id)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: model.editing?.id)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("browser-notes")
    }
}

/// What notes mode puts in the address bar's place: the composer; what a tap took, with Add Note; in a narrow pane, the open
/// note's editor.
public struct PageNotesPanel: View {
    private let model: BrowserNotesModel
    private let session: Session
    private let providers: [ProviderInfo]
    private let lastViewed: AgentID?
    private let layout: PageNotesLayout
    @Binding private var focus: PageNotesFocus
    @State private var messageFocused = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(
        model: BrowserNotesModel, session: Session, providers: [ProviderInfo], lastViewed: AgentID?, layout: PageNotesLayout,
        focus: Binding<PageNotesFocus>
    ) {
        self.model = model
        self.session = session
        self.providers = providers
        self.lastViewed = lastViewed
        self.layout = layout
        _focus = focus
    }

    public var body: some View {
        let items = PageNoteItem.items(of: model)
        Group {
            if layout == .docked, let editing = model.editing, let item = items.first(where: { $0.id == editing.id }) {
                PageNoteEditor(model: model, item: item).id(editing.id)
            } else if model.isTapped, let element = model.candidate {
                PageNotePick(model: model, element: element)
            } else {
                PageNotesComposer(
                    model: model, items: items, agents: PageNotesAgent.agents(in: session, providers: providers), lastViewed: lastViewed,
                    layout: layout, focused: $messageFocused)
            }
        }
        .frame(maxWidth: PageNotesLayout.composerWidth)
        .transition(.opacity)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: model.isTapped)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: model.editing?.id)
        .onChange(of: model.editing == nil) { _, closed in if closed, model.isActive, !messageFocused { focus.page += 1 } }
        // The composer goes while something is taken: its field must not take the keys when it comes back.
        .onChange(of: model.isTapped) { _, tapped in if tapped { messageFocused = false } }
        .onChange(of: focus.message) { messageFocused = true }
    }
}

/// The element a tap took: a larger or smaller one instead, Add Note, or none.
private struct PageNotePick: View {
    let model: BrowserNotesModel
    let element: PageElement

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            Text(verbatim: PromptNotesCard.name(of: .element(element)) ?? "")
                .font(.callout)
                .lineLimit(1)
                .accessibilityIdentifier("browser-notes-pick")
            HStack(spacing: Spacing.m) {
                step("arrow.up.left.and.arrow.down.right", String(localized: "Larger Element", bundle: #bundle), id: "larger", .parent)
                step("arrow.down.right.and.arrow.up.left", String(localized: "Smaller Element", bundle: #bundle), id: "smaller", .child)
                Spacer(minLength: 0)
                Button { model.dropPick() } label: { Image(systemName: "xmark").composerCircle() }
                    .buttonStyle(.plain)
                    .accessibilityLabel(String(localized: "Deselect Element", bundle: #bundle))
                    .accessibilityIdentifier("browser-notes-deselect")
                Button { model.addCandidate() } label: {
                    Text("Add Note", bundle: #bundle)
                        .fontWeight(.semibold)
                        .opacity(model.isAdding ? 0 : 1)
                        .overlay { if model.isAdding { ProgressView() } }
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .accessibilityIdentifier("browser-notes-add")
            }
        }
        .padding(.horizontal, Spacing.l)
        .padding(.vertical, Spacing.m)
        .glassEffect(.regular, in: .rect(cornerRadius: 20))
        .disabled(model.isAdding)
    }

    private func step(_ symbol: String, _ title: String, id: String, _ move: PageElementQuery.Move) -> some View {
        Button { model.move(move) } label: { Image(systemName: symbol).composerCircle() }
            .buttonStyle(.plain)
            .help(title)
            .accessibilityLabel(title)
            .accessibilityIdentifier("browser-notes-\(id)")
    }
}

/// What a page's touch view does with input while notes mode is on: taps, the pointer and keys go to `model`, never to the
/// page, which only scrolls. ⌘-keys are the app's.
public struct PageNotesTouchInput {
    let model: BrowserNotesModel
    /// Each change: the page takes the keys.
    let focusRequests: Int
    /// Tab: the keys go to the message.
    let focusMessage: @MainActor () -> Void

    public init(model: BrowserNotesModel, focusRequests: Int, focusMessage: @escaping @MainActor () -> Void) {
        self.model = model
        self.focusRequests = focusRequests
        self.focusMessage = focusMessage
    }

    /// False: not a key of notes mode.
    @MainActor func press(_ code: UIKeyboardHIDUsage, modifiers: UIKeyModifierFlags) -> Bool {
        guard modifiers.isDisjoint(with: [.command, .control, .alternate]) else { return false }
        switch code {
        case .keyboardUpArrow: model.move(.parent)
        case .keyboardDownArrow: model.move(.child)
        case .keyboardReturnOrEnter, .keypadEnter: model.addCandidate()
        case .keyboardEscape: model.escape()
        case .keyboardTab: focusMessage()
        default: return false
        }
        return true
    }
}
#endif
