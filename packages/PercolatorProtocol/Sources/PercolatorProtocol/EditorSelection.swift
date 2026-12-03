import Foundation

// Editor selections (#1174, added in 171): each holder reports its caret/selection (`editor.select`), the daemon carries
// it through later ops; tools read the person's selections (`editor.selection`, no consent: agents already read the files)
// and set one through `layout.reveal`'s `selection`.

extension TextOT {
    /// Where `position` (UTF-16) lands once `op` changed the text around it: text inserted at it stays after it, a
    /// replaced range holding it moves it after the replacement. THE selection map, daemon and clients.
    public static func map(_ position: Int, through op: TextOp) -> Int {
        if position <= op.offset { return position }
        if position >= op.offset + op.length { return position - op.length + op.text.utf16.count }
        return op.offset + op.text.utf16.count
    }

    /// `map` through each op in order.
    public static func map(_ position: Int, through ops: [TextOp]) -> Int {
        ops.reduce(position) { map($0, through: $1) }
    }
}

/// `editor.select`: this connection's caret (`length` 0) or selection in a buffer it holds, in UTF-16 units of the buffer
/// at `revision` (no local edit pending). Answered `.accepted`; a revision older than the daemon keeps is `notFound`.
/// Person-only. Sent when the selection moves and when the editor gains focus: the newest report is the person's.
public struct EditorSelectParams: Codable, Hashable, Sendable {
    public var sessionID: SessionID
    public var bufferID: String
    public var epoch: String
    public var revision: Int
    public var location: Int
    public var length: Int

    public init(sessionID: SessionID, bufferID: String, epoch: String, revision: Int, location: Int, length: Int) {
        self.sessionID = sessionID
        self.bufferID = bufferID
        self.epoch = epoch
        self.revision = revision
        self.location = location
        self.length = length
    }

    private enum CodingKeys: String, CodingKey { case sessionID, bufferID, epoch, revision, location, length }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sessionID = try container.decode(SessionID.self, forKey: .sessionID)
        bufferID = try container.decode(String.self, forKey: .bufferID)
        epoch = try container.decode(String.self, forKey: .epoch)
        revision = try container.decode(Int.self, forKey: .revision)
        location = try container.decode(Int.self, forKey: .location)
        length = try container.decode(Int.self, forKey: .length)
        guard revision >= 0, location >= 0, length >= 0, location <= TextOT.maxUnits, length <= TextOT.maxUnits else {
            throw DecodingError.dataCorruptedError(forKey: .location, in: container, debugDescription: "negative or huge range")
        }
    }
}

/// A range by lines and columns, 1-based like the editor strip's `Ln X, Col Y` (a column counts UTF-16 units; a line
/// break is `\n`, `\r\n` or `\r`). `layout.reveal`'s `selection` and each `EditorSelectionInfo.range`.
/// Resolving: no `column` selects whole lines `line`...`endLine ?? line` (line breaks excluded); a `column` starts there
/// and ends at (`endLine ?? line`, `endColumn`), at the end of `endLine` when only that is given, else is a caret.
/// Anything past the text clamps; a column inside a surrogate pair moves to the pair's start.
public struct EditorLineRange: Codable, Hashable, Sendable {
    public var line: Int
    public var column: Int?
    public var endLine: Int?
    public var endColumn: Int?

    public init(line: Int, column: Int? = nil, endLine: Int? = nil, endColumn: Int? = nil) {
        self.line = line
        self.column = column
        self.endLine = endLine
        self.endColumn = endColumn
    }

    private enum CodingKeys: String, CodingKey { case line, column, endLine, endColumn }

    /// Strict (a request field): every number >= 1, `endLine` >= `line`, `endColumn` only with `column`.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        line = try container.decode(Int.self, forKey: .line)
        column = try container.decodeIfPresent(Int.self, forKey: .column)
        endLine = try container.decodeIfPresent(Int.self, forKey: .endLine)
        endColumn = try container.decodeIfPresent(Int.self, forKey: .endColumn)
        guard isValid else {
            throw DecodingError.dataCorruptedError(forKey: .line, in: container, debugDescription: "invalid line range")
        }
    }

    /// Every number >= 1, `endLine` >= `line`, `endColumn` only with `column`.
    public var isValid: Bool {
        guard line >= 1, (column ?? 1) >= 1, (endLine ?? line) >= line, (endColumn ?? 1) >= 1 else { return false }
        return endColumn == nil || column != nil
    }

    /// The exact range `location`..<`location + length` of `text` (clamped to it).
    public init(location: Int, length: Int, in text: String) {
        let lines = EditorLines(text)
        let start = lines.position(of: location)
        let end = lines.position(of: location + max(0, length))
        self.init(line: start.line, column: start.column, endLine: end.line, endColumn: end.column)
    }

    /// The UTF-16 range this asks for in `text`, clamped.
    public func resolved(in text: String) -> (location: Int, length: Int) {
        let lines = EditorLines(text)
        let lastLine = endLine ?? line
        let start: Int
        let end: Int
        if let column {
            start = lines.offset(line: line, column: column)
            if let endColumn {
                end = lines.offset(line: lastLine, column: endColumn)
            } else {
                end = endLine == nil ? start : lines.lineEnd(lastLine)
            }
        } else {
            start = lines.offset(line: line, column: 1)
            end = lines.lineEnd(lastLine)
        }
        return (start, max(0, end - start))
    }
}

/// Line starts of a text (UTF-16), for `EditorLineRange`.
private struct EditorLines {
    let units: [UInt16]
    /// Start offset of each line; the last line may be empty.
    let starts: [Int]

    init(_ text: String) {
        units = Array(text.utf16)
        var starts = [0]
        var index = 0
        while index < units.count {
            let unit = units[index]
            if unit == 0x0D, index + 1 < units.count, units[index + 1] == 0x0A {
                index += 2
                starts.append(index)
            } else if unit == 0x0A || unit == 0x0D {
                index += 1
                starts.append(index)
            } else {
                index += 1
            }
        }
        self.starts = starts
    }

    /// The end of 1-based `line` before its break (clamped).
    func lineEnd(_ line: Int) -> Int {
        let index = max(0, min(line, starts.count) - 1)
        guard index + 1 < starts.count else { return units.count }
        var end = starts[index + 1]
        if end > 0, units[end - 1] == 0x0A { end -= 1 }
        if end > starts[index], units[end - 1] == 0x0D { end -= 1 }
        return end
    }

    func offset(line: Int, column: Int) -> Int {
        let index = max(0, min(line, starts.count) - 1)
        let start = starts[index]
        var location = start + max(0, min(column - 1, lineEnd(index + 1) - start))
        if location > start, location < units.count, UTF16.isTrailSurrogate(units[location]),
           UTF16.isLeadSurrogate(units[location - 1]) {
            location -= 1
        }
        return location
    }

    /// 1-based line and column of `offset` (clamped).
    func position(of offset: Int) -> (line: Int, column: Int) {
        let clamped = max(0, min(offset, units.count))
        var low = 0
        var high = starts.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if starts[mid] <= clamped { low = mid } else { high = mid - 1 }
        }
        return (low + 1, clamped - starts[low] + 1)
    }
}

/// One holder's selection as `editor.selection` answers it.
public struct EditorSelectionInfo: Codable, Hashable, Sendable {
    /// Selected text past this many UTF-16 units is cut (`truncated`).
    public static let maxTextUnits = 16_384

    /// The path as the editor opened it (workspace-relative, absolute or `~/…`).
    public var path: String
    /// The buffer's revision the offsets are against.
    public var revision: Int
    public var location: Int
    public var length: Int
    public var range: EditorLineRange
    /// The selected text (empty for a caret), cut at `maxTextUnits`.
    public var text: String
    /// Only `true` is sent.
    public var truncated: Bool?
    /// The newest report in the session (the person's current one). Only `true` is sent.
    public var current: Bool?

    public init(
        path: String, revision: Int, location: Int, length: Int, range: EditorLineRange, text: String, truncated: Bool? = nil,
        current: Bool? = nil
    ) {
        self.path = path
        self.revision = revision
        self.location = location
        self.length = length
        self.range = range
        self.text = text
        self.truncated = truncated == true ? true : nil
        self.current = current == true ? true : nil
    }

    private enum CodingKeys: String, CodingKey { case path, revision, location, length, range, text, truncated, current }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        path = try container.decode(String.self, forKey: .path)
        revision = try container.decode(Int.self, forKey: .revision)
        location = try container.decode(Int.self, forKey: .location)
        length = try container.decode(Int.self, forKey: .length)
        range = try container.decode(EditorLineRange.self, forKey: .range)
        text = try container.decode(String.self, forKey: .text)
        truncated = (try? container.decodeIfPresent(Bool.self, forKey: .truncated)) == true ? true : nil
        current = (try? container.decodeIfPresent(Bool.self, forKey: .current)) == true ? true : nil
    }

    /// `text` cut at `maxTextUnits` (never splitting a surrogate pair) and whether it was.
    public static func cut(_ text: String) -> (text: String, truncated: Bool) {
        let units = Array(text.utf16)
        guard units.count > maxTextUnits else { return (text, false) }
        var end = maxTextUnits
        if UTF16.isTrailSurrogate(units[end]), UTF16.isLeadSurrogate(units[end - 1]) { end -= 1 }
        return (String(decoding: units[..<end], as: UTF16.self), true)
    }
}

/// `editor.selection`'s answer (`editorSelections`): the session's editor selections, newest report first. Empty: no
/// editor in the session holds one.
public struct EditorSelections: Codable, Hashable, Sendable {
    /// Selections answered, at most.
    public static let maxSelections = 16

    public var selections: [EditorSelectionInfo]

    public init(selections: [EditorSelectionInfo]) {
        self.selections = selections
    }

    private enum CodingKeys: String, CodingKey { case selections }

    /// Lossy: an entry this build can't read drops alone.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        selections = try container.decode([Lossy].self, forKey: .selections).compactMap(\.value)
    }

    private struct Lossy: Decodable {
        let value: EditorSelectionInfo?
        init(from decoder: any Decoder) throws { value = try? EditorSelectionInfo(from: decoder) }
    }
}
