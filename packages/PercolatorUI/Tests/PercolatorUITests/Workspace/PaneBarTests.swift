import Foundation
import PercolatorProtocol
import SwiftUI
import Testing

@testable import PercolatorUI

/// iOS pane controls in the nav bar (#1264): one control size, at most two glass groups per pane.
@Suite(.timeLimit(.minutes(1))) struct PaneBarTests {
    private static let allOn = SimulatorToolbarState(home: true, lock: true, rotate: true, screenshot: true, controls: true)
    private static let fitZoom = SimulatorZoomButtons(zoomIn: true, zoomOut: false, fit: false, actualSize: true, isFit: true)

    @Test func everyControlIsFortyFourPoints() {
        #expect(PaneBarMetrics.control == 44)
        #expect(PaneBarMetrics.maxGroups == 2)
    }

    @Test func simulatorActionsAreHomeRotateScreenshotAndTheRestIsUnderMore() {
        let bar = SimulatorPaneBarModel.make(state: Self.allOn, zoom: Self.fitZoom, paneWidth: 800)
        #expect(bar.actions.map(\.action) == [.home, .rotate, .screenshot])
        #expect(bar.actions.allSatisfy { $0.enabled })
        #expect(bar.actions.map(\.action.identifier) == ["simulator-home", "simulator-rotate", "simulator-screenshot"])
        #expect(bar.more == [
            .controls(enabled: true), .lock(enabled: true),
            .zoomIn(enabled: true), .zoomOut(enabled: false), .fit(enabled: false), .actualSize(enabled: true),
        ])
        #expect(bar.moreEnabled)
        #expect(bar.groupCount <= PaneBarMetrics.maxGroups)
    }

    /// #1612.
    @Test func theSpeakerIsUnderMoreWhileATestRunHoldsTheDevice() {
        var state = Self.allOn
        state.sound = .muted
        let bar = SimulatorPaneBarModel.make(state: state, zoom: Self.fitZoom, paneWidth: 800)
        #expect(Array(bar.more.prefix(3)) == [.controls(enabled: true), .lock(enabled: true), .sound(.muted)])
        #expect(bar.actions.count == 3 && SimulatorPaneBarModel.MoreItem.sound(.on).enabled)
    }

    @Test func aFoldableAddsItsPosesAndHingeUnderMore() {
        var state = Self.allOn
        state.foldable = true
        state.pose = true
        state.hinge = 90
        let bar = SimulatorPaneBarModel.make(state: state, zoom: Self.fitZoom, paneWidth: 800)
        let poses = bar.more.compactMap { item -> SimulatorPose? in
            if case .pose(let pose, let enabled, _) = item, enabled { pose } else { nil }
        }
        #expect(poses == SimulatorPose.allCases)
        #expect(bar.more.contains(.pose(.half, enabled: true, active: true)))
        #expect(bar.more.contains(.hinge(enabled: true)))
        #expect(bar.actions.count == 3)
        #expect(bar.groupCount == 2)
    }

    @Test func nothingBootedDisablesEveryControlAndMore() {
        let off = SimulatorToolbarState(home: false, lock: false, rotate: false, screenshot: false, controls: false)
        let bar = SimulatorPaneBarModel.make(state: off, zoom: .make(zoom: .fit, enabled: false), paneWidth: 800)
        #expect(bar.actions.allSatisfy { !$0.enabled })
        #expect(!bar.moreEnabled)
    }

    /// A phone's pane: the chip, Screenshot and ⋯ leave the title menu its room; Home and Rotate lead ⋯.
    @Test func aNarrowPaneKeepsScreenshotOutAndHomeAndRotateUnderMore() {
        let bar = SimulatorPaneBarModel.make(state: Self.allOn, zoom: Self.fitZoom, paneWidth: 402)
        #expect(bar.actions.map(\.action) == [.screenshot])
        #expect(Array(bar.more.prefix(4)) == [.home(enabled: true), .rotate(enabled: true), .controls(enabled: true), .lock(enabled: true)])
        #expect(bar.groupCount == 2)
    }

    /// A split's half on a phone (an open Duo's right half): the chip and ⋯ only; Screenshot leads ⋯, then Home and Rotate.
    @Test func aTightPaneMovesScreenshotUnderMoreToo() {
        let bar = SimulatorPaneBarModel.make(state: Self.allOn, zoom: Self.fitZoom, paneWidth: 334)
        #expect(bar.actions.isEmpty)
        #expect(Array(bar.more.prefix(4)) == [.screenshot(enabled: true), .home(enabled: true), .rotate(enabled: true), .controls(enabled: true)])
        #expect(bar.showsChip)
        #expect(bar.groupCount == 2)
        #expect(SimulatorPaneBarModel.make(state: Self.allOn, zoom: Self.fitZoom, paneWidth: 360).actions.map(\.action) == [.screenshot])
        #expect(SimulatorPaneBarModel.make(state: Self.allOn, zoom: Self.fitZoom, paneWidth: 334, fullScreen: true).actions.count == 3)
    }

    /// Full screen (#1266): the pill holds Home, Rotate, Screenshot and ⋯ at any width, and no device chip (no picker).
    @Test func fullScreenKeepsTheActionsTogetherWithoutTheChip() {
        let bar = SimulatorPaneBarModel.make(state: Self.allOn, zoom: Self.fitZoom, paneWidth: 402, fullScreen: true)
        #expect(bar.actions.map(\.action) == [.home, .rotate, .screenshot])
        #expect(!bar.showsChip)
        #expect(Array(bar.more.prefix(2)) == [.controls(enabled: true), .lock(enabled: true)])
        #expect(SimulatorPaneBarModel.make(state: Self.allOn, zoom: Self.fitZoom, paneWidth: 402).showsChip)
    }

    @Test(arguments: [(Double.nan, false), (0, false), (402, false), (669, false), (759.9, false), (760, true), (900, true)])
    func theDeviceChipNamesTheDeviceOnlyInAWidePane(_ width: Double, _ named: Bool) {
        #expect(SimulatorPaneBarModel.chipShowsName(paneWidth: width) == named)
    }

    @Test func theIOSControlsPanelHasNoDeviceFrameRow() {
        #expect(SimulatorControlsModel.displayRows(offersFrame: false) == [.appearance, .textSize, .increaseContrast])
        #expect(SimulatorControlsModel.displayRows(offersFrame: true) == SimulatorControlsModel.displayRows)
    }

    @Test func previewBarSharesAndTogglesSourceWithModeAndCopyPathUnderMore() {
        let toolbar = FilePreviewPresentation.toolbar(path: "docs/a.md", kind: .markdown, onThisMac: false, sharesFiles: true)
        let bar = FilePreviewPresentation.paneBar(toolbar, offersChanges: true, shown: .file)
        #expect(bar.primary == [.source, .share])
        #expect(bar.more == [.mode, .copyPath])
        #expect(bar.groupCount == 2)
    }

    @Test func previewBarDropsSourceOnChangesAndModeWithoutChanges() {
        let toolbar = FilePreviewPresentation.toolbar(
            path: "a.md", kind: .markdown, onThisMac: false, unavailable: true, sharesFiles: true)
        #expect(FilePreviewPresentation.paneBar(toolbar, offersChanges: true, shown: .changes).primary.isEmpty)
        let plain = FilePreviewPresentation.paneBar(toolbar, offersChanges: false, shown: .file)
        #expect(plain.primary == [.source])
        #expect(plain.more == [.copyPath])
    }

    @MainActor @Test func aPaneShowsOnlyTheControlsItsOwnSurfacePublished() {
        let state = WorkspaceViewState()
        let bar = PaneBarContent(id: AnyHashable("diff"), key: 1, view: AnyView(EmptyView())).tagged(.diff)
        state.setPaneBar(bar, for: .left)
        #expect(state.paneBar(for: .left, showing: .diff) == bar)
        // The pane now shows another tab whose surface published nothing (yet): no leftover controls.
        #expect(state.paneBar(for: .left, showing: .files) == nil)
        #expect(state.paneBar(for: .right, showing: .diff) == nil)
        state.setPaneBar(nil, for: .left)
        #expect(state.paneBar(for: .left, showing: .diff) == nil)
    }

    /// #1284: ◫ swapped the one pane's simulator for the agent; the leaving simulator's controls reached the pane after it
    /// already showed the agent. The bar names its own surface, so they never show over the agent.
    @MainActor @Test func aLeavingSurfacesControlsNeverShowOverTheNextOne() {
        let state = WorkspaceViewState()
        let simulator = Surface.simulator(SimulatorTabID(host: HostID(rawValue: "h"), local: "s"))
        let agent = Surface.agent(AgentID(host: HostID(rawValue: "h"), local: "a"))
        state.setPaneBar(PaneBarContent(id: AnyHashable("sim"), key: 1, view: AnyView(EmptyView())).tagged(simulator), for: .left)
        #expect(state.paneBar(for: .left, showing: agent) == nil)
        #expect(state.paneBar(for: .left, showing: simulator) != nil)
        // Untagged controls belong to no surface: never shown.
        state.setPaneBar(PaneBarContent(id: AnyHashable("x"), key: 1, view: AnyView(EmptyView())), for: .left)
        #expect(state.paneBar(for: .left, showing: agent) == nil)
    }

    /// A closed split's right half and a session left behind keep no views (their closures hold the surfaces' objects).
    @MainActor @Test func clearingDropsTheStoredControls() {
        let state = WorkspaceViewState()
        let bar = PaneBarContent(id: AnyHashable("diff"), key: 1, view: AnyView(EmptyView()))
        state.setPaneBar(bar.tagged(.diff), for: .left)
        state.setPaneBar(bar.tagged(.files), for: .right)
        state.clearPaneBars(.right)
        #expect(state.paneBar(for: .right, showing: .files) == nil)
        #expect(state.paneBar(for: .left, showing: .diff) == bar.tagged(.diff))
        state.clearPaneBars()
        #expect(state.paneBar(for: .left, showing: .diff) == nil)
    }

    @MainActor @Test func paneBarsCompareByIdAndKey() {
        let view = AnyView(EmptyView())
        #expect(PaneBarContent(id: AnyHashable("a"), key: 1, view: view) == PaneBarContent(id: AnyHashable("a"), key: 1, view: view))
        #expect(PaneBarContent(id: AnyHashable("a"), key: 1, view: view) != PaneBarContent(id: AnyHashable("b"), key: 1, view: view))
        #expect(PaneBarContent(id: AnyHashable("a"), key: 1, view: view) != PaneBarContent(id: AnyHashable("a"), key: 2, view: view))
        #expect(PaneBarContent(id: AnyHashable("a"), key: 1, view: view) != PaneBarContent(id: AnyHashable("a"), key: "1", view: view))
        // The device under the title changing is a new bar: the title reads it.
        #expect(PaneBarContent(id: AnyHashable("a"), key: 1, subtitle: "iPhone 17", view: view)
            != PaneBarContent(id: AnyHashable("a"), key: 1, subtitle: "iPad Pro", view: view))
    }
}
