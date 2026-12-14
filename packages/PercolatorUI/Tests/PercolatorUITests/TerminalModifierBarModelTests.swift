import CoreGraphics
import Foundation
import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct TerminalModifierBarModelTests {
    private let start = ContinuousClock.Instant.now
    private let esc: UInt8 = 0x1B

    @Test func theBarShowsEscCtrlAltTabArrowsAndFourSymbols() {
        #expect(TerminalBarKey.groups.map { $0.map(\.title) } == [
            ["esc", "ctrl", "alt", "tab"], ["←", "↑", "↓", "→"], ["~", "|", "/", "-"],
        ])
        let ids = TerminalBarKey.groups.flatMap { $0 }.map(\.accessibilityIdentifier)
        #expect(Set(ids).count == ids.count, "every key has its own id")
    }

    @Test func voiceOverReadsEveryKeyByName() {
        #expect(TerminalBarKey.groups.flatMap { $0 }.map(\.accessibilityLabel) == [
            "Escape", "Control", "Alt", "Tab", "Left Arrow", "Up Arrow", "Down Arrow", "Right Arrow", "~", "|", "/", "-",
        ])
    }

    @Test func plainKeysSendTheirXtermBytes() {
        func send(_ key: TerminalBarKey, appCursor: Bool = false) -> [UInt8]? {
            key.bytes(control: false, alternate: false, applicationCursor: appCursor)
        }
        #expect(send(.escape) == [esc])
        #expect(send(.tab) == [0x09])
        #expect(send(.up) == [esc, 0x5B, 0x41])
        #expect(send(.left) == [esc, 0x5B, 0x44])
        #expect(send(.up, appCursor: true) == [esc, 0x4F, 0x41], "application cursor mode: SS3")
        #expect(send(.text("|")) == Array("|".utf8))
        #expect(send(.control) == nil && send(.alternate) == nil, "modifiers only latch")
    }

    @Test func modifiedArrowsUseTheCSIParameterWhateverTheCursorMode() {
        #expect(TerminalBarKey.right.bytes(control: true, alternate: false, applicationCursor: true) == Array("\u{1B}[1;5C".utf8))
        #expect(TerminalBarKey.down.bytes(control: false, alternate: true, applicationCursor: false) == Array("\u{1B}[1;3B".utf8))
        #expect(TerminalBarKey.left.bytes(control: true, alternate: true, applicationCursor: false) == Array("\u{1B}[1;7D".utf8))
    }

    @Test func ctrlMapsCharactersWithAControlCodeAndAltPrefixesEscape() {
        #expect(TerminalBarKey.text("/").bytes(control: true, alternate: false, applicationCursor: false) == [0x1F])
        #expect(TerminalBarKey.text("~").bytes(control: true, alternate: false, applicationCursor: false) == [0x1E])
        #expect(TerminalBarKey.text("-").bytes(control: true, alternate: false, applicationCursor: false) == Array("-".utf8), "no control code: plain")
        #expect(TerminalBarKey.text("|").bytes(control: false, alternate: true, applicationCursor: false) == [esc] + Array("|".utf8))
        #expect(TerminalBarKey.escape.bytes(control: false, alternate: true, applicationCursor: false) == [esc, esc])
        #expect(TerminalBarKey.controlCode(for: "c") == 0x03 && TerminalBarKey.controlCode(for: "C") == 0x03)
        #expect(TerminalBarKey.controlCode(for: " ") == 0x00 && TerminalBarKey.controlCode(for: "?") == 0x7F)
    }

    @Test func aTapArmsForOneKeyThenReleases() {
        var model = TerminalModifierBarModel()
        #expect(model.press(.control, applicationCursor: false, at: start) == nil)
        #expect(model.control.state == .armed)
        #expect(model.press(.up, applicationCursor: false, at: start + .seconds(2)) == Array("\u{1B}[1;5A".utf8))
        #expect(model.control.state == .off, "spent on the key")
        #expect(model.press(.up, applicationCursor: false, at: start + .seconds(3)) == [esc, 0x5B, 0x41])
    }

    @Test func aDoubleTapLocksUntilTappedAgain() {
        var latch = TerminalModifierLatch()
        latch.tap(at: start)
        latch.tap(at: start + .milliseconds(200))
        #expect(latch.state == .locked)
        latch.used()
        latch.used()
        #expect(latch.state == .locked, "a locked modifier survives keys")
        latch.tap(at: start + .seconds(5))
        #expect(latch.state == .off)
    }

    @Test func aSlowSecondTapReleasesInsteadOfLocking() {
        var latch = TerminalModifierLatch()
        latch.tap(at: start)
        latch.tap(at: start + TerminalModifierLatch.doubleTapInterval + .milliseconds(1))
        #expect(latch.state == .off)
        latch.tap(at: start + .seconds(10))
        #expect(latch.state == .armed, "a fresh tap arms again")
    }

    @Test func keyboardTypingSpendsArmedModifiersButKeepsLockedOnes() {
        var model = TerminalModifierBarModel()
        _ = model.press(.control, applicationCursor: false, at: start)
        _ = model.press(.control, applicationCursor: false, at: start + .milliseconds(100))
        _ = model.press(.alternate, applicationCursor: false, at: start + .seconds(1))
        model.typed()
        #expect(model.control.state == .locked)
        #expect(model.alternate.state == .off)
    }

    @Test func theBarShowsOnlyOverASoftwareKeyboard() {
        // A hardware keyboard: the keyboard area is the bar alone, or nothing once it collapsed, or an iPad's pill.
        #expect(!TerminalModifierBarModel.showsBar(keyboardHeight: 44, barHeight: 44))
        #expect(!TerminalModifierBarModel.showsBar(keyboardHeight: 0, barHeight: 0))
        #expect(!TerminalModifierBarModel.showsBar(keyboardHeight: 60, barHeight: 0))
        // A software keyboard, the bar on it or collapsed: it shows (again).
        #expect(TerminalModifierBarModel.showsBar(keyboardHeight: 336, barHeight: 44))
        #expect(TerminalModifierBarModel.showsBar(keyboardHeight: 226, barHeight: 0))
        // iPhone landscape's short keyboard still counts.
        #expect(TerminalModifierBarModel.showsBar(keyboardHeight: 44 + 162, barHeight: 44))
    }
}

@Suite(.timeLimit(.minutes(1))) struct TerminalCellGeometryTests {
    @Test func theCellSizeSnapsToThePixelGridLikeSwiftTerm() {
        let size = TerminalCellGeometry.cellSize(advance: 7.83, ascent: 11.2, descent: 3.1, leading: 0, scale: 3)
        #expect(size.width == (7.83 * 3).rounded() / 3)
        #expect(size.height == 15)
        let tiny = TerminalCellGeometry.cellSize(advance: 0, ascent: 0, descent: 0, leading: 0, scale: 0)
        #expect(tiny == CGSize(width: 1, height: 1), "never zero")
    }

    @Test func aPointMapsToItsCellAndOutsideTheGridToNothing() {
        let cell = CGSize(width: 8, height: 16)
        #expect(TerminalCellGeometry.cell(at: CGPoint(x: 0, y: 0), cellSize: cell, cols: 80, rows: 24)! == (0, 0))
        #expect(TerminalCellGeometry.cell(at: CGPoint(x: 17, y: 33), cellSize: cell, cols: 80, rows: 24)! == (2, 2))
        #expect(TerminalCellGeometry.cell(at: CGPoint(x: 639.9, y: 383.9), cellSize: cell, cols: 80, rows: 24)! == (79, 23))
        #expect(TerminalCellGeometry.cell(at: CGPoint(x: 640, y: 10), cellSize: cell, cols: 80, rows: 24) == nil, "past the last column")
        #expect(TerminalCellGeometry.cell(at: CGPoint(x: 10, y: 384), cellSize: cell, cols: 80, rows: 24) == nil, "below the last row")
        #expect(TerminalCellGeometry.cell(at: CGPoint(x: -1, y: 10), cellSize: cell, cols: 80, rows: 24) == nil)
    }

    @Test func aTapOpensALinkOnlyWhenTheProgramDoesNotTrackTheMouse() {
        #expect(TerminalCellGeometry.tapOpensLink(mouseReporting: .off))
        #expect(!TerminalCellGeometry.tapOpensLink(mouseReporting: .clicks))
        #expect(!TerminalCellGeometry.tapOpensLink(mouseReporting: .anyMotion))
    }
}
