import Foundation
import Testing

/// A horizontal `ScrollView` inside a `.safeAreaBar` loses clicks on macOS 27 (#1485): once an AppKit view under the bar
/// (the composer's text view, the transcript's table) has taken a click, AppKit hit-tests a press on the bar to the
/// scroll view's platform container and no SwiftUI gesture sees it, so a tab bar's tabs stopped selecting. Tab bars
/// sit above their surface instead. A `.safeAreaBar` closure names neither `ScrollView(` nor `TabBar(` (which
/// scrolls). Scans the repo via `#filePath`.
@Suite(.timeLimit(.minutes(3)), .offThePool) struct SafeAreaBarScrollGuardTests {
    static let bar = ".safeAreaBar("
    static let forbidden = ["ScrollView(", "TabBar("]

    /// 1-based lines of every `.safeAreaBar(` whose content closure names a forbidden token.
    static func scan(_ source: String) -> [Int] {
        let chars = Array(source)
        let token = Array(bar)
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
        #expect(!EmptyStateFillGuardTests.sources().isEmpty)
        for (url, source) in try EmptyStateFillGuardTests.sources(naming: Self.bar) {
            findings += Self.scan(source).map { "\(url.lastPathComponent):\($0)" }
        }
        #expect(findings.isEmpty, "put the scrolling bar above its content, not in a .safeAreaBar (#1485): \(findings)")
    }

    // MARK: The scanner itself

    @Test func aScrollingBarIsFoundAndAPlainOneIsNot() {
        let source = """
            Body()
                .safeAreaBar(edge: .top, spacing: 0) {
                    TabBar(facts: facts)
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
