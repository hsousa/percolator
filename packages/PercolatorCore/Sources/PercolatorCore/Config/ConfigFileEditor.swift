import Foundation
import Synchronization

/// Targeted text edits of a JSON5 config file (`.percolator.json`, `.percolator.local.json`): set, insert or remove one
/// key path, keeping comments, key order, indentation and every byte it doesn't touch. A file that doesn't parse is
/// never rewritten.
struct ConfigFileEditor: Sendable {
    enum EditError: Error, Equatable {
        case invalid(file: String, reason: String), io(String)
        /// The path is a symbolic link (dangling or not) or not a regular file: never written (a repo could commit a link
        /// pointing anywhere, e.g. the global config). `reason` completes "<file> …".
        case notRegularFile(file: String, reason: String)
    }

    /// Only what settings need. Nested here: PercolatorProtocol's `JSONValue` (dictionary-backed) is used across Core.
    enum JSONValue: Sendable, Equatable {
        case string(String)
        case bool(Bool)
        case int(Int)
        /// A finite number that isn't an `Int`.
        case number(Double)
        /// Members in order.
        case object([(String, JSONValue)])
        case array([JSONValue])
        case null

        static func == (lhs: JSONValue, rhs: JSONValue) -> Bool {
            switch (lhs, rhs) {
            case let (.string(a), .string(b)): a == b
            case let (.bool(a), .bool(b)): a == b
            case let (.int(a), .int(b)): a == b
            case let (.number(a), .number(b)): a == b
            case (.null, .null): true
            case let (.object(a), .object(b)): a.elementsEqual(b) { $0.0 == $1.0 && $0.1 == $1.1 }
            case let (.array(a), .array(b)): a == b
            default: false
            }
        }
    }

    static let newFile = "{\n  \"version\": 1\n}\n"
    static let notJSON5 = "not valid JSON5"

    /// Pure: returns the new text. `keyPath` e.g. `["appearance", "tint"]`; `value` nil removes the key (no-op when
    /// absent). Values are encoded compactly (`{"symbol": "x"}`). Throws `.invalid(file: "", …)`.
    static func edit(_ text: String, keyPath: [String], value: JSONValue?) throws(EditError) -> String {
        guard !keyPath.isEmpty else { throw .invalid(file: "", reason: "empty key path") }
        let bytes = Array(text.utf8)
        try validate(bytes)
        guard let root = try? JSON5Scanner.root(of: bytes) else { throw .invalid(file: "", reason: notJSON5) }
        var layout = Layout(bytes: bytes)
        var object = root
        for (depth, key) in keyPath.enumerated() {
            guard let index = object.members.lastIndex(where: { $0.key == key }) else {
                guard let value else { return text }
                layout.insert(Array(keyPath[depth...]), value: value, into: object)
                return layout.result
            }
            let member = object.members[index]
            if depth == keyPath.count - 1 {
                if let value {
                    layout.edits.append(.init(range: member.valueStart..<member.valueEnd, text: encode(value)))
                } else {
                    layout.remove(index, in: object)
                }
                return layout.result
            }
            guard let child = member.object else {
                throw .invalid(file: "", reason: "\(keyPath[...depth].joined(separator: ".")) is not an object")
            }
            object = child
        }
        return text
    }

    /// Reads `file` (missing → `newFile`; removal on a missing file is a no-op), edits, checks the result parses, and
    /// writes atomically keeping the file's POSIX permissions. `.invalid` names the file by its last path component.
    /// `file` itself (`lstat`) must be a regular file or absent: a symbolic link (dangling or not) or anything else →
    /// `.notRegularFile`, nothing written. Directory components are followed. `newFileMode`: the exact mode of a file this
    /// creates (nil = 0666 & ~umask); an existing file's mode is always kept.
    static func apply(file: URL, keyPath: [String], value: JSONValue?, newFileMode: Int? = nil) throws(EditError) {
        try apply(file: file, edits: [(keyPath: keyPath, value: value)], newFileMode: newFileMode)
    }

    /// `apply` for several key paths, edited in order and written once: any refused edit writes nothing. A missing file is
    /// created only when some edit sets a value.
    static func apply(file: URL, edits: [(keyPath: [String], value: JSONValue?)], newFileMode: Int? = nil) throws(EditError) {
        try apply(file: file, newFileMode: newFileMode) { _ in edits }
    }

    /// `apply` whose edits `plan` derives from the file's current text (`newFile` when it doesn't exist), read once: an edit
    /// that depends on what the file holds (#750: `worktrees.reuse` as a bool) sees the text it edits.
    static func apply(
        file: URL, newFileMode: Int? = nil, plan: (String) -> [(keyPath: [String], value: JSONValue?)]
    ) throws(EditError) {
        // One read-edit-rename at a time in this process: two writers of one file (`project.updateSetting`,
        // `simulator.services`) never lose each other's edit.
        try writes.withLock { _ throws(EditError) in try unlockedApply(file: file, newFileMode: newFileMode, plan: plan) }
    }

    private static let writes = Mutex(())

    private static func unlockedApply(
        file: URL, newFileMode: Int?, plan: (String) -> [(keyPath: [String], value: JSONValue?)]
    ) throws(EditError) {
        let name = file.lastPathComponent
        let target = file
        let manager = FileManager.default
        var permissions: Int? = newFileMode
        let existed = try regularFileExists(target, name: name)
        let text: String
        let edits: [(keyPath: [String], value: JSONValue?)]
        if existed {
            let data: Data
            do { data = try Data(contentsOf: target) } catch { throw .io("\(name): \(error.localizedDescription)") }
            guard let decoded = String(data: data, encoding: .utf8) else { throw .invalid(file: name, reason: "not UTF-8") }
            text = decoded
            edits = plan(text)
            permissions = (try? manager.attributesOfItem(atPath: target.path))?[.posixPermissions] as? Int
        } else {
            edits = plan(newFile)
            guard edits.contains(where: { $0.value != nil }) else { return }
            text = newFile
        }
        var edited = text
        do {
            for change in edits { edited = try edit(edited, keyPath: change.keyPath, value: change.value) }
            try validate(Array(edited.utf8))
        } catch {
            if case let .invalid(_, reason) = error { throw .invalid(file: name, reason: reason) }
            throw error
        }
        if existed, edited == text { return }
        // Temp file beside the target, created with the target's mode (the umask can only narrow it, never widen it) and
        // set to exactly that mode before any byte is written: it is never more readable than the original.
        let temp = target.deletingLastPathComponent().appending(path: ".\(target.lastPathComponent).\(UUID().uuidString).tmp")
        do {
            let fd = open(temp.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, mode_t(permissions ?? 0o666))
            guard fd >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: nil) }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            if let permissions, fchmod(fd, mode_t(permissions)) != 0 {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: nil)
            }
            try handle.write(contentsOf: Data(edited.utf8))
            try handle.close()
            guard rename(temp.path, target.path) == 0 else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: nil)
            }
        } catch {
            try? manager.removeItem(at: temp)
            throw .io("\(name): \(error.localizedDescription)")
        }
    }

    /// Whether `file` exists as a regular file, not following a final symbolic link; absent → false.
    static func regularFileExists(_ file: URL, name: String) throws(EditError) -> Bool {
        var info = stat()
        guard lstat(file.path, &info) == 0 else {
            let code = errno
            if code == ENOENT { return false }
            throw .io("\(name): \(String(cString: strerror(code)))")
        }
        switch info.st_mode & S_IFMT {
        case S_IFREG: return true
        case S_IFLNK: throw .notRegularFile(file: name, reason: "is a symbolic link; Percolator won't write through it")
        default: throw .notRegularFile(file: name, reason: "isn't a regular file; Percolator won't write to it")
        }
    }

    /// Parses like the loader does; the top level must be an object.
    private static func validate(_ bytes: [UInt8]) throws(EditError) {
        guard let parsed = try? JSONSerialization.jsonObject(with: Data(bytes), options: .json5Allowed) else {
            throw .invalid(file: "", reason: notJSON5)
        }
        guard parsed is NSDictionary else { throw .invalid(file: "", reason: "top level is not an object") }
    }

    static func encode(_ value: JSONValue) -> String {
        switch value {
        case let .string(string): encode(string)
        case let .bool(flag): flag ? "true" : "false"
        case let .int(number): String(number)
        case let .number(number): String(number)
        case .null: "null"
        case let .object(members): "{" + members.map { "\(encode($0.0)): \(encode($0.1))" }.joined(separator: ", ") + "}"
        case let .array(items): "[" + items.map { encode($0) }.joined(separator: ", ") + "]"
        }
    }

    static func encode(_ string: String) -> String {
        var out = "\""
        for scalar in string.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case "\u{08}": out += "\\b"
            case "\u{0C}": out += "\\f"
            case _ where scalar.value < 0x20 || scalar.value == 0x2028 || scalar.value == 0x2029:
                out += "\\u" + String(repeating: "0", count: 4 - String(scalar.value, radix: 16).count) + String(scalar.value, radix: 16)
            default: out.unicodeScalars.append(scalar)
            }
        }
        return out + "\""
    }
}

/// Collects non-overlapping byte-range replacements against the original text.
private struct Layout {
    struct Edit {
        var range: Range<Int>
        var text: String
    }

    typealias Object = JSON5Scanner.Object

    let bytes: [UInt8]
    var edits: [Edit] = []

    init(bytes: [UInt8]) { self.bytes = bytes }

    var result: String {
        var out = bytes
        // Back to front; insertions at the same offset end up in the order they were added.
        let ordered = edits.enumerated().sorted { ($0.element.range.lowerBound, $0.offset) > ($1.element.range.lowerBound, $1.offset) }
        for edit in ordered.map(\.element) {
            out.replaceSubrange(edit.range, with: Array(edit.text.utf8))
        }
        return String(decoding: out, as: UTF8.self)
    }

    // MARK: insert

    /// Appends `keys[0]` as the last member of `object`, creating `keys[1...]` as nested objects.
    mutating func insert(_ keys: [String], value: ConfigFileEditor.JSONValue, into object: Object) {
        let objectIndent = indent(ofLineAt: object.open)
        guard let last = object.members.last else {
            insertIntoEmpty(keys, value: value, object: object, objectIndent: objectIndent)
            return
        }
        guard startsOwnLine(last.keyStart) else {
            let text = Self.member(keys[...], value: value, indent: "", unit: nil)
            if let comma = last.comma {
                edits.append(Edit(range: comma + 1..<comma + 1, text: " \(text),"))
            } else {
                edits.append(Edit(range: last.valueEnd..<last.valueEnd, text: ", \(text)"))
            }
            return
        }
        let memberIndent = indent(ofLineAt: last.keyStart)
        let unit = memberIndent.count > objectIndent.count && memberIndent.hasPrefix(objectIndent)
            ? String(memberIndent.dropFirst(objectIndent.count))
            : Self.unit(for: memberIndent)
        let text = Self.member(keys[...], value: value, indent: memberIndent, unit: unit)
        if last.comma == nil { edits.append(Edit(range: last.valueEnd..<last.valueEnd, text: ",")) }
        let at = lineEnd(after: last.end) ?? last.end
        insertText("\n\(memberIndent)\(text)\(last.comma == nil ? "" : ",")", at: at..<at)
    }

    private mutating func insertIntoEmpty(_ keys: [String], value: ConfigFileEditor.JSONValue, object: Object, objectIndent: String) {
        let interior = object.open + 1..<object.close
        if bytes[interior].contains(0x0A), startsOwnLine(object.close) {
            let closeIndent = indent(ofLineAt: object.close)
            let memberIndent = closeIndent + Self.unit(for: closeIndent)
            let text = Self.member(keys[...], value: value, indent: memberIndent, unit: Self.unit(for: closeIndent))
            let at = lineStart(of: object.close)
            insertText("\(memberIndent)\(text)\n", at: at..<at)
            return
        }
        let unit = Self.unit(for: objectIndent)
        let memberIndent = objectIndent + unit
        let text = "\n\(memberIndent)\(Self.member(keys[...], value: value, indent: memberIndent, unit: unit))\n\(objectIndent)"
        let range = bytes[interior].allSatisfy(Self.isWhitespace) ? interior : object.close..<object.close
        insertText(text, at: range)
    }

    /// `"k": v`, or `"k": {…}` nesting the rest of `keys`; `unit` nil renders nested objects on one line.
    private static func member(_ keys: ArraySlice<String>, value: ConfigFileEditor.JSONValue, indent: String, unit: String?) -> String {
        let key = ConfigFileEditor.encode(keys.first ?? "")
        guard keys.count > 1 else { return "\(key): \(ConfigFileEditor.encode(value))" }
        guard let unit else { return "\(key): {\(member(keys.dropFirst(), value: value, indent: "", unit: nil))}" }
        let inner = indent + unit
        return "\(key): {\n\(inner)\(member(keys.dropFirst(), value: value, indent: inner, unit: unit))\n\(indent)}"
    }

    private static func unit(for indent: String) -> String { indent.contains("\t") ? "\t" : "  " }

    /// Adds generated text, its line breaks matching the file's (CRLF when the file uses it). Encoded values never
    /// contain a raw line feed.
    private mutating func insertText(_ text: String, at range: Range<Int>) {
        let crlf = zip(bytes, bytes.dropFirst()).contains { $0 == 0x0D && $1 == 0x0A }
        edits.append(Edit(range: range, text: crlf ? text.replacingOccurrences(of: "\n", with: "\r\n") : text))
    }

    // MARK: remove

    /// Deletes member `index` with its comma (the whole line when it sits alone on it); an emptied object becomes `{}`.
    mutating func remove(_ index: Int, in object: Object) {
        let member = object.members[index]
        let line = wholeLine(of: member)
        if object.members.count == 1 {
            let range = line ?? member.keyStart..<member.end
            let rest = bytes[object.open + 1..<range.lowerBound] + bytes[range.upperBound..<object.close]
            edits.append(Edit(range: rest.allSatisfy(Self.isWhitespace) ? object.open + 1..<object.close : range, text: ""))
            return
        }
        let previous = index > 0 ? object.members[index - 1] : nil
        let dropsPreviousComma = index == object.members.count - 1 && member.comma == nil
        if let line {
            edits.append(Edit(range: line, text: ""))
            if dropsPreviousComma, let comma = previous?.comma { edits.append(Edit(range: comma..<comma + 1, text: "")) }
            return
        }
        if dropsPreviousComma, let comma = previous?.comma { edits.append(Edit(range: comma..<comma + 1, text: "")) }
        var start = member.keyStart
        var end = member.end
        if lineEnd(after: member.end) != nil {
            while start > 0, bytes[start - 1] == 0x20 || bytes[start - 1] == 0x09 { start -= 1 }
        } else {
            while end < bytes.count, bytes[end] == 0x20 || bytes[end] == 0x09 { end += 1 }
        }
        edits.append(Edit(range: start..<end, text: ""))
    }

    /// The member's full line incl. its newline (and a trailing `//` comment), when nothing else shares the line.
    private func wholeLine(of member: JSON5Scanner.Member) -> Range<Int>? {
        guard startsOwnLine(member.keyStart), let end = lineEnd(after: member.end) else { return nil }
        var upper = end
        if upper < bytes.count, bytes[upper] == 0x0D { upper += 1 }
        if upper < bytes.count, bytes[upper] == 0x0A { upper += 1 }
        return lineStart(of: member.keyStart)..<upper
    }

    // MARK: lines

    private static func isWhitespace(_ byte: UInt8) -> Bool { [0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x20].contains(byte) }

    private func lineStart(of offset: Int) -> Int {
        var start = offset
        while start > 0, bytes[start - 1] != 0x0A, bytes[start - 1] != 0x0D { start -= 1 }
        return start
    }

    private func startsOwnLine(_ offset: Int) -> Bool {
        bytes[lineStart(of: offset)..<offset].allSatisfy { $0 == 0x20 || $0 == 0x09 }
    }

    private func indent(ofLineAt offset: Int) -> String {
        let start = lineStart(of: offset)
        var end = start
        while end < bytes.count, bytes[end] == 0x20 || bytes[end] == 0x09 { end += 1 }
        return String(decoding: bytes[start..<end], as: UTF8.self)
    }

    /// Offset of the line break (or end of text) after `offset` when only blanks, `/* … */` comments closing on the
    /// same line and a `//` comment lie between.
    private func lineEnd(after offset: Int) -> Int? {
        var at = offset
        while true {
            while at < bytes.count, bytes[at] == 0x20 || bytes[at] == 0x09 { at += 1 }
            guard at + 1 < bytes.count, bytes[at] == UInt8(ascii: "/") else { break }
            if bytes[at + 1] == UInt8(ascii: "/") {
                while at < bytes.count, bytes[at] != 0x0A, bytes[at] != 0x0D { at += 1 }
                break
            }
            guard bytes[at + 1] == UInt8(ascii: "*") else { break }
            var close = at + 2
            while close + 1 < bytes.count, !(bytes[close] == UInt8(ascii: "*") && bytes[close + 1] == UInt8(ascii: "/")) {
                if bytes[close] == 0x0A || bytes[close] == 0x0D { return nil }
                close += 1
            }
            guard close + 1 < bytes.count else { return nil }
            at = close + 2
        }
        return at == bytes.count || bytes[at] == 0x0A || bytes[at] == 0x0D ? at : nil
    }
}
