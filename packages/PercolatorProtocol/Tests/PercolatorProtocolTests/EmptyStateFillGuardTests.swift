import Foundation
import Testing

/// SwiftUI sizes a `ContentUnavailableView` to its content, so beside a bar or header the empty state and the bar float
/// mid-tab or sink to its foot (#1238 Diff, then Tasks). Every one in the packages and apps takes PercolatorUI's
/// `.emptyStateFill()` as its first modifier (a background or transition after it covers the filled view). The chain is
/// what follows the type: argument lists, trailing and labeled trailing closures, and `.member` calls (`.search(text:)`
/// is the view itself), up to the first token that is none of those. Scans the repo via `#filePath`.
@Suite(.timeLimit(.minutes(1))) struct EmptyStateFillGuardTests {
    static let roots = ["packages", "apps"]
    static let type = "ContentUnavailableView"
    static let fill = "emptyStateFill"

    static func sources() -> [URL] {
        roots.flatMap { root -> [URL] in
            let base = AgentsDocSizeGuardTests.repoRoot.appending(path: root)
            let walker = FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil)
            return (walker?.allObjects as? [URL] ?? []).filter {
                $0.pathExtension == "swift" && !$0.path.contains("/.build/") && !$0.path.contains("/Tests/")
            }
        }
    }

    /// The sources naming `token`, from `urls`: every file's bytes are searched, only those naming it are decoded. A debug
    /// build's scan by `Character` over every file took ~5 s of CPU, past the time limit on a loaded Mac (#1543).
    static func sources(naming token: String, in urls: [URL] = sources()) throws -> [(url: URL, source: String)] {
        let bytes = Data(token.utf8)
        return try urls.compactMap { url in
            let data = try Data(contentsOf: url)
            return data.range(of: bytes) == nil ? nil : (url, String(decoding: data, as: UTF8.self))
        }
    }

    /// 1-based lines of every `ContentUnavailableView` whose first modifier isn't `.emptyStateFill()`.
    static func scan(_ source: String) -> [Int] {
        let chars = Array(source)
        let token = Array(type)
        var findings: [Int] = []
        var index = 0
        while index + token.count <= chars.count {
            if chars[index] == "/", index + 1 < chars.count, chars[index + 1] == "/" {
                index = skipLine(chars, index)
                continue
            }
            if chars[index] == "\"" {
                index = skipString(chars, index)
                continue
            }
            guard Array(chars[index..<index + token.count]) == token, index == 0 || !isIdentifier(chars[index - 1]) else {
                index += 1
                continue
            }
            let end = index + token.count
            if end < chars.count, isIdentifier(chars[end]) {
                index = end
                continue
            }
            let (members, next) = chain(chars, from: end)
            if members.first(where: { $0 != "search" }) != fill { findings.append(chars[..<index].filter { $0 == "\n" }.count + 1) }
            index = next
        }
        return findings
    }

    static func isIdentifier(_ char: Character) -> Bool { char.isLetter || char.isNumber || char == "_" }

    static func skipLine(_ chars: [Character], _ start: Int) -> Int {
        var index = start
        while index < chars.count, chars[index] != "\n" { index += 1 }
        return index
    }

    static func skipString(_ chars: [Character], _ start: Int) -> Int {
        var index = start + 1
        while index < chars.count, chars[index] != "\"" {
            index += chars[index] == "\\" ? 2 : 1
        }
        return index + 1
    }

    static func skipGroup(_ chars: [Character], _ start: Int) -> Int {
        var depth = 0
        var index = start
        while index < chars.count {
            switch chars[index] {
            case "\"": index = skipString(chars, index); continue
            case "/" where index + 1 < chars.count && chars[index + 1] == "/": index = skipLine(chars, index); continue
            case "(", "{", "[": depth += 1
            case ")", "}", "]":
                depth -= 1
                if depth == 0 { return index + 1 }
            default: break
            }
            index += 1
        }
        return index
    }

    static func skipSpace(_ chars: [Character], _ start: Int) -> Int {
        var index = start
        while index < chars.count {
            if chars[index].isWhitespace {
                index += 1
            } else if chars[index] == "/", index + 1 < chars.count, chars[index + 1] == "/" {
                index = skipLine(chars, index)
            } else {
                break
            }
        }
        return index
    }

    static func identifier(_ chars: [Character], _ start: Int) -> (String, Int) {
        var index = start
        while index < chars.count, isIdentifier(chars[index]) { index += 1 }
        return (String(chars[start..<index]), index)
    }

    /// The `.member` names of the chain starting at `start`, and where it ends.
    static func chain(_ chars: [Character], from start: Int) -> ([String], Int) {
        var members: [String] = []
        var index = start
        var end = start
        while true {
            let next = skipSpace(chars, index)
            guard next < chars.count else { return (members, end) }
            switch chars[next] {
            case "(", "{":
                index = skipGroup(chars, next)
            case ".":
                let (name, after) = identifier(chars, next + 1)
                guard !name.isEmpty else { return (members, end) }
                members.append(name)
                index = after
            default:
                // A labeled trailing closure (`description: {`).
                let (label, after) = identifier(chars, next)
                let brace = skipSpace(chars, after)
                guard !label.isEmpty, brace < chars.count, chars[brace] == ":" else { return (members, end) }
                let open = skipSpace(chars, brace + 1)
                guard open < chars.count, chars[open] == "{" else { return (members, end) }
                index = skipGroup(chars, open)
            }
            end = index
        }
    }

    @Test func everyEmptyStateFillsItsSpace() throws {
        var findings: [String] = []
        var seen = 0
        for (url, source) in try Self.sources(naming: Self.type) {
            seen += source.components(separatedBy: Self.type).count - 1
            findings += Self.scan(source).map { "\(url.lastPathComponent):\($0)" }
        }
        #expect(seen > 0)
        #expect(findings.isEmpty, "a ContentUnavailableView without .emptyStateFill() first sizes to its content: \(findings)")
    }

    // MARK: The scanner itself

    @Test func onlyFilesNamingTheTokenAreRead() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "naming-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let texts = ["first": "\(Self.type)()", "last": "let é = 1\nText()\n\(Self.type)", "none": "ContentUnavailable View", "empty": ""]
        for (name, text) in texts { try text.write(to: folder.appending(path: name), atomically: true, encoding: .utf8) }
        let found = try Self.sources(naming: Self.type, in: texts.keys.sorted().map { folder.appending(path: $0) })
        #expect(found.map(\.url.lastPathComponent) == ["first", "last"])
        #expect(found.map(\.source) == [texts["first"], texts["last"]])
        #expect(found.map { Self.scan($0.source) } == [[1], [3]])
    }

    @Test func aChainWithTheFillPasses() {
        let source = """
            ContentUnavailableView {
                Label("x", systemImage: "y")
            } description: {
                Text("d")
            } actions: {
                Button("b") {}
            }
            .emptyStateFill()
            ContentUnavailableView("x", systemImage: "y", description: Text("(")).emptyStateFill()
            ContentUnavailableView.search(text: query)
                // why
                .emptyStateFill()
                .padding()
            // ContentUnavailableView in a comment
            let name = "ContentUnavailableView"
            """
        #expect(Self.scan(source).isEmpty)
    }

    @Test func aChainWithoutTheFillIsFound() {
        let source = """
            VStack {
                ContentUnavailableView { Text("x") }
                    .accessibilityIdentifier("x")
                Text("y").emptyStateFill()
                if empty { ContentUnavailableView("x", systemImage: "y") }
                ContentUnavailableView("x", systemImage: "y")
                    .background(.red)
                    .emptyStateFill()
            }
            """
        #expect(Self.scan(source) == [2, 5, 6])
    }
}
