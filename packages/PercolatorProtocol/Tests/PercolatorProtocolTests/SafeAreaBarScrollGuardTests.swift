import Foundation
import Testing

/// A horizontal `ScrollView` inside a `.safeAreaBar` loses clicks on macOS 27 (#1485): once an AppKit view under the bar
/// (the composer's text view, the transcript's table) has taken a click, AppKit hit-tests a press on the bar to the
/// scroll view's platform container and no SwiftUI gesture sees it, so a tab strip's tabs stopped selecting. Tab strips
/// sit above their surface instead. A `.safeAreaBar` closure names neither `ScrollView(` nor `EditorTabStrip(` (which
/// scrolls). Scans the repo via `#filePath`.
@Suite(.timeLimit(.minutes(1))) struct SafeAreaBarScrollGuardTests {
    static let forbidden = ["ScrollView(", "EditorTabStrip("]

    /// 1-based lines of every `.safeAreaBar(` whose content closure names a forbidden token.
    static func scan(_ source: String) -> [Int] {
        let chars = Array(source)
        let token = Array(".safeAreaBar(")
        var findings: [Int] = []
        var index = 0
        while index + token.count <= chars.count {
            guard Array(chars[index..<index + token.count]) == token else { index += 1; continue }
            let line = chars[..<index].count { $0 == "\n" } + 1
            guard let open = chars[(index + token.count)...].firstIndex(of: "{") else { break }
            var depth = 0
            var close = open
            for cursor in open..<chars.count {
                if chars[cursor] == "{" { depth += 1 }
                if chars[cursor] == "}" { depth -= 1 }
                if depth == 0 { close = cursor; break }
            }
            let body = String(chars[open...close])
            if forbidden.contains(where: body.contains) { findings.append(line) }
            index = close + 1
        }
        return findings
    }

    @Test func noSafeAreaBarHoldsAScrollView() throws {
        var findings: [String] = []
        for url in EmptyStateFillGuardTests.sources() {
            let source = try String(contentsOf: url, encoding: .utf8)
            findings += Self.scan(source).map { "\(url.lastPathComponent):\($0)" }
        }
        #expect(findings.isEmpty, "put the scrolling bar above its content, not in a .safeAreaBar (#1485): \(findings)")
    }

    // MARK: The scanner itself

    @Test func aScrollingBarIsFoundAndAPlainOneIsNot() {
        let source = """
            Body()
                .safeAreaBar(edge: .top, spacing: 0) {
                    EditorTabStrip(facts: facts)
                }
            Other()
                .safeAreaBar(edge: .bottom) { HStack { Text("a") } }
            Third()
                .safeAreaBar(edge: .top) {
                    ScrollView(.horizontal) { Text("b") }
                }
            """
        #expect(Self.scan(source) == [2, 8])
    }
}
