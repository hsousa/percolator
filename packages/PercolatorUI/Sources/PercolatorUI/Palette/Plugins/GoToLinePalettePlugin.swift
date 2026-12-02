import Foundation

/// Go to line (#1171): while a text preview is the focused tab (`document`), `:120` or `:120:4` at the palette's root is
/// one row, "Go to line 120, column 4" (clamped to the file), whose Return moves that editor's caret there. ⌘L opens the
/// palette on `:`; typing `:` works too. Without a document the query is an ordinary one.
@MainActor public final class GoToLinePalettePlugin: PalettePlugin {
    public static let itemID = "go-to-line"
    public static let section = PaletteSection(id: "go-to-line", title: String(localized: "Go to Line", bundle: #bundle), order: 0)

    public let id = "go-to-line"
    public let sections: [PaletteSection] = [GoToLinePalettePlugin.section]
    private weak var document: EditorDocument?
    private let name: String

    /// `name`: the file's, shown under the row.
    public init(document: EditorDocument?, name: String) {
        self.document = document
        self.name = name
    }

    public func directItems(for query: String, in context: PaletteContext) -> [PaletteItem]? {
        guard let document else { return nil }
        // ⌘L's opening `:`: nothing to go to yet, and no daemon is asked for ":".
        if query.trimmingCharacters(in: .whitespaces) == ":" { return [] }
        guard let request = EditorGoToLine.parse(query) else { return nil }
        let target = EditorGoToLine.target(request, lines: document.lines, text: document.text)
        let title = request.column == nil
            ? String(localized: "Go to line \(target.line)", bundle: #bundle)
            : String(localized: "Go to line \(target.line), column \(target.column)", bundle: #bundle)
        let count = document.lines.lineCount
        let lines = count == 1 ? String(localized: "1 line", bundle: #bundle) : String(localized: "\(count) lines", bundle: #bundle)
        let clamped = EditorGoToLine.Request(line: target.line, column: target.column)
        return [PaletteItem(
            id: Self.itemID, title: title, subtitle: "\(name) — \(lines)", symbol: "arrow.right.to.line", section: Self.section.id,
            actions: [PaletteAction(id: "go", title: String(localized: "Go", bundle: #bundle)) { [weak document] in
                document?.goTo(clamped)
            }],
            recordsUse: false)]
    }
}
