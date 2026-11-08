import Foundation
import Testing
@testable import PercolatorClient

@Suite("TerminalFontSetting", .timeLimit(.minutes(1)))
struct TerminalFontSettingTests {
    @Test func keysAndBoundsArePinned() {
        #expect(TerminalFontSetting.familyKey == "terminalFontFamily")
        #expect(TerminalFontSetting.sizeKey == "terminalFontSize")
        #expect(TerminalFontSetting.defaultSize == 13)
        #expect(TerminalFontSetting.sizeRange == 9...24)
    }

    @Test func nothingStoredIsSystemMonoAtDefaultSize() {
        let setting = TerminalFontSetting(storedFamily: nil, storedSize: nil)
        #expect(setting.family == nil)
        #expect(setting.size == 13)
    }

    @Test func familyAndInRangeSizeAreKept() {
        let setting = TerminalFontSetting(storedFamily: "Menlo", storedSize: 16)
        #expect(setting.family == "Menlo")
        #expect(setting.size == 16)
    }

    @Test func sizeBoundsAreInclusive() {
        #expect(TerminalFontSetting(storedFamily: nil, storedSize: 9).size == 9)
        #expect(TerminalFontSetting(storedFamily: nil, storedSize: 24).size == 24)
    }

    @Test func sizeBelowRangeClampsToLowerBound() {
        #expect(TerminalFontSetting(storedFamily: nil, storedSize: 3).size == 9)
        #expect(TerminalFontSetting(storedFamily: nil, storedSize: -5).size == 9)
        #expect(TerminalFontSetting(storedFamily: nil, storedSize: -.infinity).size == 9)
    }

    @Test func sizeAboveRangeClampsToUpperBound() {
        #expect(TerminalFontSetting(storedFamily: nil, storedSize: 100).size == 24)
        #expect(TerminalFontSetting(storedFamily: nil, storedSize: .infinity).size == 24)
    }

    @Test func nanSizeFallsBackToDefault() {
        #expect(TerminalFontSetting(storedFamily: nil, storedSize: .nan).size == 13)
    }

    @Test func emptyFamilyIsSystemMono() {
        #expect(TerminalFontSetting(storedFamily: "", storedSize: nil).family == nil)
    }

    @Test func whitespaceFamilyIsSystemMono() {
        #expect(TerminalFontSetting(storedFamily: "  \t\n ", storedSize: nil).family == nil)
    }

    @Test func familyIsTrimmed() {
        #expect(TerminalFontSetting(storedFamily: "  Menlo ", storedSize: nil).family == "Menlo")
    }
}
