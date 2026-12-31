import Foundation

/// The panel gallery fixture (`Resources/Panels/PanelGallery.json`, ADR 0050): pages of view trees that together draw
/// every panel component in every data state the spec lists. Mac and iOS renderers, their screenshot tests and the
/// dev-visible gallery panel all read it; client-only states (hover, selection, focus, pressed, busy) are applied on
/// top by the tests. Spec: `docs/internals/panels.md`.
public enum PanelGallery {
    public struct Page: Sendable {
        public let id: String
        public let title: String
        /// Keys from `coverage` this page draws.
        public let covers: [String]
        /// The page's view tree as the program would print it.
        public let tree: Data
    }

    /// THE list of component states the gallery must draw, one key per spec bullet (`docs/internals/panels.md`
    /// Gallery coverage). A new component or state adds its key here and a page covering it.
    public static let coverage: [String] = [
        "root.badge",
        "toolbar.segmented", "toolbar.picker", "toolbar.search", "toolbar.button", "toolbar.button.primary",
        "toolbar.button.disabled", "toolbar.toggle", "toolbar.toggle.on", "toolbar.spacer",
        "toolbar.picker.prominent", "toolbar.picker.sections", "toolbar.menu", "toolbar.menu.active", "toolbar.menu.button",
        "list.selection.single", "list.selection.multi",
        "list.section", "list.section.footer", "list.section.collapsible", "list.section.empty",
        "list.header.detail", "list.header.form",
        "list.row.title", "list.row.subtitle", "list.row.body", "list.row.long", "list.row.icon.plain",
        "list.row.icon.tinted", "list.row.icon.role", "list.row.check", "list.row.check.on",
        "list.row.badges", "list.row.badges.alone", "list.row.badges.overflow", "list.row.badge.roles", "list.row.badge.tint",
        "list.row.accessory.text", "list.row.accessory.date", "list.row.accessory.count", "list.row.accessory.symbol",
        "list.row.accessory.progress", "list.row.accessory.spinner",
        "list.row.actions", "list.row.action.destructive", "list.row.action.confirm", "list.row.disabled",
        "list.row.children", "list.row.children.collapsed", "list.row.children.deep",
        "list.detail.inline", "list.detail.lazy", "list.detail.form",
        "table.column", "table.column.width", "table.column.hidden", "table.sort", "table.header", "table.group", "table.group.empty",
        "table.cell.value", "table.cell.badges", "table.cell.action", "table.cell.blank", "table.row.children", "table.detail",
        "detail.fields", "detail.text", "detail.text.monospaced", "detail.text.markdown", "detail.actions", "detail.sections",
        "detail.image.asks", "detail.image.loading", "detail.image.loaded", "detail.image.animated", "detail.image.failed", "detail.image.refused",
        "form.text", "form.textarea", "form.picker", "form.segmented", "form.toggle", "form.required", "form.error",
        "form.disabled", "form.help", "form.submit", "form.cancel", "form.date", "form.date.time", "form.sheet",
        "grid.tile", "grid.tile.tinted", "grid.tile.badges", "grid.tile.long", "grid.tile.actions", "grid.tile.bare",
        "board.column", "board.column.tinted", "board.column.empty", "board.column.limit", "board.column.locked",
        "board.card", "board.card.badges", "board.card.long", "board.card.detail", "board.card.detail.lazy", "board.move",
        "state.empty", "state.empty.action", "state.loading", "state.error", "state.error.retry",
        "unknown.node",
    ]

    public enum LoadError: Error { case missingResource, malformed }

    /// The fixture's pages in order.
    public static func pages() throws -> [Page] {
        try pages(in: Bundle.module.url(forResource: "PanelGallery", withExtension: "json"))
    }

    static func pages(in url: URL?) throws -> [Page] {
        guard let url else { throw LoadError.missingResource }
        return try pages(from: Data(contentsOf: url))
    }

    static func pages(from data: Data) throws -> [Page] {
        let root = try JSONSerialization.jsonObject(with: data)
        guard let pages = (root as? [String: Any])?["pages"] as? [[String: Any]] else { throw LoadError.malformed }
        return try pages.map { page in
            guard let id = page["id"] as? String, let title = page["title"] as? String,
                  let covers = page["covers"] as? [String], let tree = page["tree"] as? [String: Any] else {
                throw LoadError.malformed
            }
            return Page(id: id, title: title, covers: covers, tree: try JSONSerialization.data(withJSONObject: tree, options: [.sortedKeys]))
        }
    }
}
