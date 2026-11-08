import AppKit
import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct SymbolGridTests {
    @Test func curatedNamesResolveAsSystemSymbols() {
        let bad = SymbolCatalog.names.filter { NSImage(systemSymbolName: $0, accessibilityDescription: nil) == nil }
        #expect(bad.isEmpty, "unknown symbols: \(bad)")
    }

    @Test func curatedListIsSizedAndUnique() {
        #expect(SymbolCatalog.names.count >= 120)
        #expect(Set(SymbolCatalog.names).count == SymbolCatalog.names.count)
    }

    @Test func emptyQueryShowsAll() {
        #expect(SymbolCatalog.filter("") == SymbolCatalog.names)
        #expect(SymbolCatalog.filter("   ") == SymbolCatalog.names)
    }

    @Test func filterIsCaseInsensitiveSubstring() {
        let result = SymbolCatalog.filter("TERMINAL")
        #expect(!result.isEmpty)
        #expect(result.allSatisfy { $0.localizedCaseInsensitiveContains("terminal") })
        #expect(result == SymbolCatalog.names.filter { $0.contains("terminal") })
    }

    @Test func exactValidNameIsOffered() {
        #expect(SymbolCatalog.exactEntry("  star.circle  ", isValid: { $0 == "star.circle" }) == "star.circle")
    }

    @Test func invalidNameIsNotOffered() {
        #expect(SymbolCatalog.exactEntry("not.a.symbol", isValid: { _ in false }) == nil)
        #expect(SymbolCatalog.exactEntry("", isValid: { _ in true }) == nil)
    }

    @Test func exactEntryHiddenWhenAlreadyListed() {
        let name = SymbolCatalog.names[0]
        #expect(SymbolCatalog.exactEntry(name, isValid: { _ in true }) == nil)
    }

    @Test func systemValidationResolvesRealSymbols() {
        #expect(SymbolCatalog.isSystemSymbol("star.circle"))
        #expect(!SymbolCatalog.isSystemSymbol("definitely.not.a.symbol"))
    }
}
