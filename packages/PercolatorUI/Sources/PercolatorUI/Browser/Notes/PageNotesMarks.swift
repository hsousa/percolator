import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// Notes mode over a page on iOS (#1647) or a device on both platforms (#1648): the element taken, the pins and, unless the
/// layout is docked, the open note beside its pin. Catches nothing in its empty parts: the view below reports input to `model`.
public struct PageNotesMarks: View {
    private let model: TabNotesModel
    private let geometry: PageNotesGeometry
    private let layout: PageNotesLayout
    private let panelTop: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// `panelTop`: where `PageNotesPanel` starts, in the coordinates of the view below.
    public init(model: TabNotesModel, geometry: PageNotesGeometry, layout: PageNotesLayout, panelTop: CGFloat) {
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
                    model: model, item: item, geometry: geometry, composerHeight: max(0, geometry.room.maxY - panelTop))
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
