import Foundation
import Testing

/// The palette marks the current pick with `PaletteItem.isChecked`, drawn at the row's end (#1327). A "checkmark" row
/// symbol indents that row past its neighbours, or replaces its icon. So a file that builds palette rows or actions names
/// "checkmark" only to draw it (`Image(systemName: "checkmark")`). Scans the repo via `#filePath`.
@Suite(.timeLimit(.minutes(1))) struct PaletteCheckmarkGuardTests {
    static func buildsPaletteRows(_ source: String) -> Bool {
        source.contains("PaletteItem(") || source.contains("PaletteAction(")
    }

    /// 1-based lines naming "checkmark" other than to draw it.
    static func scan(_ source: String) -> [Int] {
        source.split(separator: "\n", omittingEmptySubsequences: false).enumerated().compactMap { index, line in
            line.replacing("Image(systemName: \"checkmark\")", with: "").contains("\"checkmark\"") ? index + 1 : nil
        }
    }

    @Test func noPaletteRowTakesACheckmarkSymbol() throws {
        var findings: [String] = []
        var seen = 0
        for url in EmptyStateFillGuardTests.sources() {
            let source = try String(contentsOf: url, encoding: .utf8)
            guard Self.buildsPaletteRows(source) else { continue }
            seen += 1
            findings += Self.scan(source).map { "\(url.lastPathComponent):\($0)" }
        }
        #expect(seen > 0)
        #expect(findings.isEmpty, "mark the current pick with isChecked, not a \"checkmark\" symbol: \(findings)")
    }

    // MARK: The scanner itself

    @Test func aCheckmarkSymbolIsFoundAndADrawnOneIsNot() {
        let source = """
            PaletteItem(id: "a", title: "A", symbol: "checkmark", section: "s", actions: [])
            symbol: current ? "checkmark" : nil,
            Image(systemName: "checkmark").accessibilityHidden(true)
            symbol: "checkmark.circle",
            """
        #expect(Self.scan(source) == [1, 2])
    }
}
