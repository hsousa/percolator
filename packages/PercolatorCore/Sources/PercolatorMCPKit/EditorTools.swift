import Foundation
import PercolatorProtocol

/// The editor selection tools (#1174): read where the person's caret or selection is in this session's open editors, and
/// select a range in a file's preview tab for them. Reading needs no consent (decided on #1174: agents already read the
/// files; a selection only says where the person is in one). Selecting is a one-shot `layout.reveal` with a range.
public enum EditorTools {
    public static let all: [ToolDefinition] = [selection, select]

    /// The largest line or column number taken.
    static let maxNumber = Int(Int32.max)

    static let selection = ToolDefinition(
        name: "editor_selection",
        description: """
            Read the person's caret or selection in the files they have open for editing in this Percolator session's \
            preview tabs: the file's path, the range as line:column (1-based; a column counts UTF-16 units) and the \
            selected text. The newest is the one the person is in now ("current"); others are where they left other \
            files or windows. Use it when the person says "this", "here" or "the selected code".
            """,
        inputSchema: SimulatorTools.schema([:])
    ) { arguments, context in
        _ = try Arguments(arguments, allowed: [])
        return ToolResult(text: describe(try await context.editorSelections()))
    }

    static let select = ToolDefinition(
        name: "editor_select",
        description: """
            Show the person a range of a file: opens the file's preview tab in this Percolator session (like \
            workspace_open kind file; an open tab is reused where it is), shows it and selects the range there, \
            scrolled into view. line alone selects that whole line; end_line extends it to whole lines; column \
            (with end_line/end_column) selects from that column; column alone puts the caret there. Lines and columns \
            are 1-based (a column counts UTF-16 units); past the end they clamp. Only windows showing this session follow it.
            """,
        inputSchema: SimulatorTools.schema([
            "path": .object([
                "type": .string("string"), "description": .string("The file, workspace-relative or absolute."),
            ]),
            "line": .object(["type": .string("integer"), "minimum": .number(1), "description": .string("First line (1-based).")]),
            "column": .object(["type": .string("integer"), "minimum": .number(1), "description": .string("Column on line to start at (1-based).")]),
            "end_line": .object(["type": .string("integer"), "minimum": .number(1), "description": .string("Last line (default line).")]),
            "end_column": .object([
                "type": .string("integer"), "minimum": .number(1),
                "description": .string("Column on end_line where the selection ends (exclusive, 1-based); needs column."),
            ]),
        ], required: ["path", "line"])
    ) { arguments, context in
        let args = try Arguments(arguments, allowed: ["path", "line", "column", "end_line", "end_column"])
        let path = try args.string("path")
        guard !path.isEmpty, path.utf8.count <= WorkspaceTools.maxPathBytes, !path.contains(where: { $0 == "\0" || $0.isNewline }) else {
            throw ToolError("path must be a file's path, workspace-relative or absolute")
        }
        guard let line = try args.integer("line", in: 1...maxNumber) else { throw ToolError("line is required") }
        let range = EditorLineRange(
            line: line, column: try args.integer("column", in: 1...maxNumber), endLine: try args.integer("end_line", in: 1...maxNumber),
            endColumn: try args.integer("end_column", in: 1...maxNumber)
        )
        if let endLine = range.endLine, endLine < line { throw ToolError("end_line must not be before line") }
        if range.endColumn != nil, range.column == nil { throw ToolError("end_column needs column") }
        if let column = range.column, let endColumn = range.endColumn, (range.endLine ?? line) == line, endColumn < column {
            throw ToolError("end_column must not be before column on the same line")
        }
        let tab = try await context.openPreview(path: path, region: nil)
        let surface = Surface.preview(tab.id)
        let name = "\(WorkspaceTab.reference(surface)) (file \"\(SimulatorFormat.sanitized(tab.path, max: 200))\")"
        do {
            try await context.reveal(surface, selection: range)
        } catch {
            throw ToolError("Opened \(name), but selecting failed: \(ToolResult.failure(error).text)")
        }
        return ToolResult(text: "Showed \(name) with \(describe(range)) selected (text files; an image or PDF just shows).")
    }

    // MARK: Text

    static func describe(_ range: EditorLineRange) -> String {
        let lastLine = range.endLine ?? range.line
        guard let column = range.column else {
            return lastLine == range.line ? "line \(range.line)" : "lines \(range.line)-\(lastLine)"
        }
        if let endColumn = range.endColumn { return "\(range.line):\(column)-\(lastLine):\(endColumn)" }
        return range.endLine == nil ? "the caret at \(range.line):\(column)" : "\(range.line):\(column) to the end of line \(lastLine)"
    }

    static func describe(_ selections: EditorSelections) -> String {
        guard !selections.selections.isEmpty else {
            return "The person has no caret in this session: no file is open for editing in a preview tab."
        }
        var lines = ["The person's editor carets and selections, newest first:"]
        for (index, info) in selections.selections.enumerated() {
            let path = SimulatorFormat.sanitized(info.path, max: 1000)
            let start = "\(info.range.line):\(info.range.column ?? 1)"
            let end = "\(info.range.endLine ?? info.range.line):\(info.range.endColumn ?? info.range.column ?? 1)"
            let current = info.current == true ? " (current)" : ""
            guard info.length > 0 else {
                lines.append("\(index + 1).\(current) \"\(path)\": caret at \(start), no selection")
                continue
            }
            let cut = info.truncated == true ? ", text cut to its first \(EditorSelectionInfo.maxTextUnits) units" : ""
            lines.append("\(index + 1).\(current) \"\(path)\": selected \(start) to \(end) (\(info.length) UTF-16 units\(cut)):")
            // Indented, split at every line break (`\r`, U+2028 too), so the file's own lines can't pass for entries.
            lines += info.text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map { "    " + $0 }
        }
        return lines.joined(separator: "\n")
    }
}
