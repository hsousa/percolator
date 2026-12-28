#if os(macOS)
import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// Notes mode over a browser tab's page (#1646): the element to pick, the notes' pins, the open editor and the composer.
/// Lies over the page view and catches nothing in its empty parts: the page view itself reports pointer and keys to
/// `model`. iOS: `PageNotesMarks` and `PageNotesPanel`.
public struct PageNotesOverlay: View {
    private let model: BrowserNotesModel
    private let session: Session
    private let providers: [ProviderInfo]
    private let lastViewed: AgentID?
    private let geometry: PageNotesGeometry
    private let messageFocusRequests: Int
    private let focusPage: @MainActor () -> Void
    @State private var composerHeight: CGFloat = 0
    @State private var messageFocused = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// `messageFocusRequests`: each change moves the keys to the message (Tab on the page). `focusPage` gives them back.
    public init(
        model: BrowserNotesModel, session: Session, providers: [ProviderInfo], lastViewed: AgentID?, geometry: PageNotesGeometry,
        messageFocusRequests: Int = 0, focusPage: @escaping @MainActor () -> Void
    ) {
        self.model = model
        self.session = session
        self.providers = providers
        self.lastViewed = lastViewed
        self.geometry = geometry
        self.messageFocusRequests = messageFocusRequests
        self.focusPage = focusPage
    }

    private var items: [PageNoteItem] { PageNoteItem.items(of: model) }

    public var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear.allowsHitTesting(false)
            PageNotesHighlight(model: model, geometry: geometry)
            PageNotesPins(model: model, items: items, geometry: geometry)
            PageNotesComposer(
                model: model, items: items, agents: PageNotesAgent.agents(in: session, providers: providers), lastViewed: lastViewed,
                focused: $messageFocused)
                .onGeometryChange(for: CGFloat.self, of: { $0.size.height }, action: { composerHeight = $0 })
                .frame(maxWidth: PageNotesLayout.composerWidth)
                .padding(Spacing.m)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            if let editing = model.editing, let item = items.first(where: { $0.id == editing.id }) {
                PageNoteEditorPlacement(model: model, item: item, geometry: geometry, composerHeight: composerHeight + Spacing.m)
                    .id(editing.id)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: model.editing?.id)
        .onChange(of: model.editing == nil) { _, closed in if closed, model.isActive, !messageFocused { focusPage() } }
        .onChange(of: messageFocusRequests) { messageFocused = true }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("browser-notes")
    }
}
#endif
