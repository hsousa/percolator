import PercolatorProtocol
import SwiftUI

/// The simulator pane's nav-bar controls on iOS (#1264): Home, Rotate and Screenshot as one group, everything else
/// (the controls panel, Lock, a foldable's poses and hinge, zoom) under ⋯ (`simulator-controls`). Narrower panes move
/// Home and Rotate (`wideMinWidth`), then Screenshot (`screenshotMinWidth`), to the head of ⋯.
struct SimulatorPaneBarModel: Equatable, Sendable {
    enum Action: CaseIterable, Sendable {
        case home, rotate, screenshot

        var identifier: String {
            switch self {
            case .home: "simulator-home"
            case .rotate: "simulator-rotate"
            case .screenshot: "simulator-screenshot"
            }
        }
    }

    struct ActionItem: Equatable, Sendable {
        var action: Action
        var enabled: Bool
    }

    enum MoreItem: Equatable, Sendable {
        case screenshot(enabled: Bool), home(enabled: Bool), rotate(enabled: Bool)
        /// Notes mode (#1648).
        case notes(PageNotesOffer)
        case controls(enabled: Bool)
        case lock(enabled: Bool)
        /// Only while a test run that mutes holds the device (#1612).
        case sound(SimulatorSound)
        case pose(SimulatorPose, enabled: Bool, active: Bool)
        case hinge(enabled: Bool)
        case zoomIn(enabled: Bool), zoomOut(enabled: Bool), fit(enabled: Bool), actualSize(enabled: Bool)

        var enabled: Bool {
            switch self {
            case .screenshot(let on), .home(let on), .rotate(let on), .controls(let on), .lock(let on), .pose(_, let on, _), .hinge(let on), .zoomIn(let on), .zoomOut(let on),
                 .fit(let on), .actualSize(let on): on
            case .sound: true
            case .notes(let offer): offer.isEnabled
            }
        }
    }

    var actions: [ActionItem]
    var more: [MoreItem]

    /// The pane width from which the device chip names the device and Home and Rotate sit beside Screenshot: the bar
    /// keeps room for its leading button and the title menu beside them. Narrower (a phone, an open Duo's 669 pt where
    /// the wide controls pushed the sidebar button and the title menu off the bar), the chip shows its glyph only and
    /// Home and Rotate lead ⋯.
    static let wideMinWidth: Double = 760

    /// The pane width from which Screenshot keeps its button beside the chip. Narrower (a split's half on a phone, an open
    /// Duo's right half above all, whose bar also gives way to the status bar), it leads ⋯ so the title keeps some room.
    static let screenshotMinWidth: Double = 360

    var groupCount: Int { (actions.isEmpty && !showsChip ? 0 : 1) + (more.isEmpty ? 0 : 1) }
    /// ⋯ opens only when something in it works.
    var moreEnabled: Bool { more.contains { $0.enabled } }

    /// The device chip (the picker) leads the first group; never in full screen (#1266: the pill has no picker).
    var showsChip = true
    /// Notes mode's button beside its ⋯ item: with room for it, or with notes not sent yet. Never in full screen.
    var notes: SimulatorNotesItem?

    /// `fullScreen` (#1266): the cover's pill, at any width Home, Rotate and Screenshot together, no device chip.
    static func make(state: SimulatorToolbarState, zoom: SimulatorZoomButtons, paneWidth: Double, fullScreen: Bool = false,
                     notes: SimulatorNotesItem? = nil) -> Self {
        let wide = fullScreen || chipShowsName(paneWidth: paneWidth)
        // Unmeasured (0, NaN) is not tight: the first bar stays the one a measured phone pane gets.
        let tight = !fullScreen && paneWidth.isFinite && paneWidth > 0 && paneWidth < screenshotMinWidth
        let screenshot = ActionItem(action: .screenshot, enabled: state.screenshot)
        let actions = wide
            ? [ActionItem(action: .home, enabled: state.home), ActionItem(action: .rotate, enabled: state.rotate), screenshot]
            : tight ? [] : [screenshot]
        var more: [MoreItem] = tight ? [.screenshot(enabled: state.screenshot)] : []
        if !wide { more += [.home(enabled: state.home), .rotate(enabled: state.rotate)] }
        if let notes, !fullScreen { more.append(.notes(notes.offer)) }
        more += [.controls(enabled: state.controls), .lock(enabled: state.lock)]
        if let sound = state.sound { more.append(.sound(sound)) }
        if state.foldable {
            let nearest = SimulatorPose.nearest(hinge: state.hinge)
            more += SimulatorPose.allCases.map { .pose($0, enabled: state.pose, active: $0 == nearest) }
            more.append(.hinge(enabled: state.pose))
        }
        more += [.zoomIn(enabled: zoom.zoomIn), .zoomOut(enabled: zoom.zoomOut), .fit(enabled: zoom.fit),
                 .actualSize(enabled: zoom.actualSize)]
        return Self(actions: actions, more: more, showsChip: !fullScreen,
                    notes: notes.flatMap { !fullScreen && (wide || ($0.count > 0 && !tight)) ? $0 : nil })
    }

    static func chipShowsName(paneWidth: Double) -> Bool { paneWidth.isFinite && paneWidth >= wideMinWidth }
}

extension SimulatorControlsModel {
    /// The display rows; without the frame toggle where the device is always drawn frameless (iOS inline, #1264).
    static func displayRows(offersFrame: Bool) -> [DisplayRow] { offersFrame ? displayRows : displayRows.filter { $0 != .deviceFrame } }
}

/// What the simulator's nav-bar controls show (the `paneBar` key): a change takes a new view.
struct SimulatorPaneBarKey: Equatable {
    var label: SimulatorDeviceLabel
    var sections: SimulatorPickerSections
    var current: String?
    var bar: SimulatorPaneBarModel
    var controls: SimulatorControlsModel
    var values: SimulatorSettingValues
    var controlsState: SimulatorControlsState
    var hinge: Double?
    var paneWidthIsWide: Bool
}

/// The simulator pane's nav-bar controls on iOS (#1264), in two glass groups: the device chip with Home, Rotate and
/// Screenshot, then ⋯ (`simulator-controls`): Controls… (the panel as a popover below it; its pin keeps it in the pane as
/// the sheet), Lock, a foldable's poses and Hinge…, and zoom. Popovers open below the bar (#1254).
struct SimulatorPaneBar: View {
    let model: SimulatorSurfaceModel
    let current: String?
    @Binding var controls: SimulatorControlsState
    let zoom: SimulatorZoomActions
    let paneWidth: Double
    var notes: SimulatorSurfaceNotes?
    /// The full-screen pill (#1266): no device chip, the actions together.
    var fullScreen = false
    let actions: SimulatorSurfaceActions
    let onConfirmErase: @MainActor () -> Void
    let onShowPicker: @MainActor () -> Void
    @State private var pinRequested = false
    @State private var showsHinge = false
    @State private var hinge = SimulatorHingeModel()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let bar = SimulatorPaneBarModel.make(state: model.toolbar, zoom: zoom.buttons, paneWidth: paneWidth, fullScreen: fullScreen,
                                              notes: notes?.item)
        GlassEffectContainer(spacing: Spacing.s) {
            HStack(spacing: Spacing.s) {
                PaneBarGroup {
                    if bar.showsChip {
                        SimulatorDeviceButton(label: model.label, sections: model.sections, current: current, actions: actions,
                                              style: .chip(named: SimulatorPaneBarModel.chipShowsName(paneWidth: paneWidth)),
                                              onConfirmErase: onConfirmErase, onShowPicker: onShowPicker)
                    }
                    ForEach(bar.actions, id: \.action) { item in
                        PaneBarButton(systemImage: item.action.systemImage, title: item.action.title, id: item.action.identifier,
                                      enabled: item.enabled) { perform(item.action) }
                    }
                    if let notes, let item = bar.notes {
                        PageNotesButton(model: notes.model, count: item.count, offer: item.offer, id: "simulator-notes-button")
                    }
                }
                PaneBarGroup { more(bar) }
            }
        }
        // Poses off: a pending step or a cut-off drag is dropped, never sent later; its popover closes.
        .onChange(of: model.toolbar.pose) { _, pose in
            if !pose {
                hinge.reset()
                showsHinge = false
            }
        }
        .onChange(of: controls) { _, new in if new != .pinned { pinRequested = false } }
    }

    private func more(_ bar: SimulatorPaneBarModel) -> some View {
        PaneBarMenu {
            ForEach(Array(bar.more.enumerated()), id: \.offset) { _, item in moreItem(item) }
        }
        .disabled(!bar.moreEnabled)
        .help(Text("More", bundle: #bundle))
        .accessibilityLabel(Text("More", bundle: #bundle))
        .accessibilityIdentifier("simulator-controls")
        .popover(isPresented: popoverPresented, opening: .bottom) { controlsPopover }
        .popover(isPresented: $showsHinge, opening: .bottom) {
            SimulatorHingeControl(model: hinge, hinge: model.toolbar.hinge, enabled: model.toolbar.pose, fold: actions.fold)
                .padding(Spacing.l)
        }
    }

    @ViewBuilder private func moreItem(_ item: SimulatorPaneBarModel.MoreItem) -> some View {
        switch item {
        case .screenshot(let enabled):
            Button { actions.screenshot(false) } label: {
                Label { SimulatorPaneBarModel.Action.screenshot.title } icon: {
                    Image(systemName: SimulatorPaneBarModel.Action.screenshot.systemImage)
                }
            }
            .disabled(!enabled)
        case .home(let enabled):
            Button { actions.press(.home) } label: {
                Label { SimulatorPaneBarModel.Action.home.title } icon: { Image(systemName: SimulatorPaneBarModel.Action.home.systemImage) }
            }
            .disabled(!enabled)
        case .rotate(let enabled):
            Button { actions.rotate() } label: {
                Label { SimulatorPaneBarModel.Action.rotate.title } icon: { Image(systemName: SimulatorPaneBarModel.Action.rotate.systemImage) }
            }
            .disabled(!enabled)
        case .notes(let offer):
            Button { notes?.model.toggle() } label: {
                Label { Text(verbatim: offer.title) } icon: { Image(systemName: "text.bubble") }
            }
            .disabled(!offer.isEnabled)
            .accessibilityIdentifier("simulator-menu-notes")
        case .controls(let enabled):
            Button {
                withAnimation(Motion.toggle(reduceMotion: reduceMotion)) { controls = .popover }
            } label: {
                Label { Text("Controls…", bundle: #bundle) } icon: { Image(systemName: "slider.horizontal.3") }
            }
            .disabled(!enabled)
        case .lock(let enabled):
            Button { actions.press(.lock) } label: {
                Label { SimulatorBottomBarModel.Control.lock.title } icon: { Image(systemName: "lock") }
            }
            .disabled(!enabled)
        case .sound(let sound):
            let button = SimulatorSoundButton(sound: sound)
            Button { actions.setSound(button.turnsOn) } label: {
                Label { Text(verbatim: button.title) } icon: { Image(systemName: button.systemImage) }
            }
        case .pose(let pose, let enabled, let active):
            Button { hinge.pick(pose, fold: actions.fold) } label: {
                Label { pose.title } icon: { Image(systemName: active ? "checkmark" : pose.systemImage) }
            }
            .disabled(!enabled)
        case .hinge(let enabled):
            Button { showsHinge = true } label: {
                Label { Text("Hinge Angle…", bundle: #bundle) } icon: { Image(systemName: SimulatorBottomBarModel.hingeSystemImage) }
            }
            .disabled(!enabled)
        case .zoomIn(let enabled):
            zoomItem(SimulatorZoomGroup.zoomInTitle, "plus.magnifyingglass", enabled, zoom.zoomIn)
        case .zoomOut(let enabled):
            zoomItem(SimulatorZoomGroup.zoomOutTitle, "minus.magnifyingglass", enabled, zoom.zoomOut)
        case .fit(let enabled):
            zoomItem(SimulatorZoomGroup.fitTitle, "arrow.down.right.and.arrow.up.left", enabled, zoom.fit)
        case .actualSize(let enabled):
            zoomItem(SimulatorZoomGroup.actualTitle, "1.magnifyingglass", enabled, zoom.actualSize)
        }
    }

    private func zoomItem(_ title: Text, _ symbol: String, _ enabled: Bool, _ action: @escaping @MainActor () -> Void) -> some View {
        Button(action: action) { Label { title } icon: { Image(systemName: symbol) } }
            .disabled(!enabled)
    }

    private func perform(_ action: SimulatorPaneBarModel.Action) {
        switch action {
        case .home: actions.press(.home)
        case .rotate: actions.rotate()
        case .screenshot: actions.screenshot(false)
        }
    }

    /// As the Mac bar's (`SimulatorToolbar.popoverPresented`): a close the pin caused ends pinned, never hidden.
    private var popoverPresented: Binding<Bool> {
        Binding(get: { controls == .popover }, set: { shown in
            guard !shown else { return }
            controls = controls.dismissedByPopover(pinRequested: pinRequested)
            pinRequested = false
        })
    }

    private var controlsPopover: some View {
        ZStack {
            SimulatorControlsPanel.placementAnchor
            SimulatorControlsPanel(
                model: model.controls, values: model.values, offersFrame: false, actions: actions, pinned: false,
                onPin: {
                    pinRequested = controls == .popover
                    withAnimation(Motion.toggle(reduceMotion: reduceMotion)) { controls = controls.pinToggled }
                },
                onClose: {})
        }
        .frame(width: SimulatorControlsState.popoverWidth, height: SimulatorControlsState.popoverHeight)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("simulator-controls-popover")
    }
}

extension SimulatorPaneBarModel.Action {
    var systemImage: String {
        switch self {
        case .home: SimulatorBottomBarModel.Control.home.systemImage
        case .rotate: SimulatorBottomBarModel.Control.rotate.systemImage
        case .screenshot: "camera"
        }
    }

    var title: Text {
        switch self {
        case .home: SimulatorBottomBarModel.Control.home.title
        case .rotate: SimulatorBottomBarModel.Control.rotate.title
        case .screenshot: Text("Screenshot", bundle: #bundle)
        }
    }
}
