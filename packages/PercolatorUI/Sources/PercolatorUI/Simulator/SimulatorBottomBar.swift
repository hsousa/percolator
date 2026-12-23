import SwiftUI

/// What the bottom bar shows (#353, pure): Home/Lock/Rotate always, then on a foldable the three poses and the hinge
/// (inline when wide, behind `simulator-pose-hinge` when compact). Every enabled flag comes from `SimulatorToolbarState`.
struct SimulatorBottomBarModel: Equatable, Sendable {
    enum Control: CaseIterable, Sendable {
        case home, lock, rotate

        var identifier: String {
            switch self {
            case .home: "simulator-home"
            case .lock: "simulator-lock"
            case .rotate: "simulator-rotate"
            }
        }

        var systemImage: String {
            switch self {
            case .home: "house"
            case .lock: "lock"
            case .rotate: "rotate.right"
            }
        }
    }

    struct ControlItem: Equatable, Sendable {
        var control: Control
        var enabled: Bool
    }

    struct PoseItem: Equatable, Sendable {
        var pose: SimulatorPose
        var enabled: Bool
        /// The reported hinge sits on this pose (`SimulatorPose.nearest`).
        var active: Bool
    }

    enum Hinge: Equatable, Sendable {
        case inline(enabled: Bool), popover(enabled: Bool)
    }

    var controls: [ControlItem]
    /// Empty unless the device is foldable.
    var poses: [PoseItem]
    /// nil unless the device is foldable.
    var hinge: Hinge?
    /// Pose buttons show their titles (a wide foldable bar).
    var labeled: Bool

    static let hingeIdentifier = "simulator-pose-hinge"
    static let hingeSystemImage = "angle"

    /// A compact foldable bar carries seven icons: they narrow (22 pt) so it fits a 200 pt pane.
    var iconWidth: CGFloat { !poses.isEmpty && !labeled ? 22 : 28 }

    static func make(state: SimulatorToolbarState, layout: SimulatorBottomBarLayout) -> SimulatorBottomBarModel {
        let controls = [ControlItem(control: .home, enabled: state.home), ControlItem(control: .lock, enabled: state.lock),
                        ControlItem(control: .rotate, enabled: state.rotate)]
        guard state.foldable else { return SimulatorBottomBarModel(controls: controls, poses: [], hinge: nil, labeled: false) }
        let nearest = SimulatorPose.nearest(hinge: state.hinge)
        let wide = layout == .wide
        return SimulatorBottomBarModel(
            controls: controls,
            poses: SimulatorPose.allCases.map { PoseItem(pose: $0, enabled: state.pose, active: $0 == nearest) },
            hinge: wide ? .inline(enabled: state.pose) : .popover(enabled: state.pose),
            labeled: wide)
    }

    /// The compact hinge popover stays open only while poses are enabled and the bar is compact.
    static func keepsHingePopover(pose: Bool, layout: SimulatorBottomBarLayout) -> Bool {
        pose && layout == .compact
    }
}

/// The simulator's bottom glass capsule (#353), mirroring the physical device: Home, Lock, Rotate, Pointer on an iPad, then on a foldable a
/// divider, the pose buttons and the hinge (inline slider + readout when wide; compact: `simulator-pose-hinge` opens a
/// popover with the same control, closed when `pose` turns off; value shown/hidden). `pose` turning off resets the hinge
/// model (nothing pending is sent). Icon-only buttons carry `.help` + accessibility label.
struct SimulatorBottomBar: View {
    let state: SimulatorToolbarState
    let layout: SimulatorBottomBarLayout
    let actions: SimulatorSurfaceActions
    /// The mouse drives the device's own pointer (#1544), offered only on a device that has one; nil on a host without
    /// a mouse (iOS).
    var usesPointer: Binding<Bool>?
    @State private var hinge = SimulatorHingeModel()
    @State private var showsHinge = false

    var body: some View {
        let model = SimulatorBottomBarModel.make(state: state, layout: layout)
        let dense = model.iconWidth < 28
        HStack(spacing: dense ? Spacing.xxs : Spacing.xs) {
            ForEach(model.controls, id: \.control) { item in
                SimulatorIconButton(systemImage: item.control.systemImage, title: item.control.title,
                                    id: item.control.identifier, enabled: item.enabled, width: model.iconWidth) {
                    perform(item.control)
                }
            }
            if state.pointer, let usesPointer {
                SimulatorIconButton(systemImage: "cursorarrow", title: Text("Pointer", bundle: #bundle), id: "simulator-pointer",
                                    enabled: true, help: Text("Use your mouse as the iPad's pointer", bundle: #bundle),
                                    width: model.iconWidth) {
                    usesPointer.wrappedValue.toggle()
                }
                .background(Capsule().fill(Color.accentColor.opacity(usesPointer.wrappedValue ? 0.2 : 0)))
                .accessibilityAddTraits(usesPointer.wrappedValue ? .isSelected : [])
            }
            if let hingeKind = model.hinge {
                Divider().frame(height: 20)
                SimulatorPoseGroup(poses: model.poses, labeled: model.labeled, iconWidth: model.iconWidth) { pose in
                    hinge.pick(pose, fold: actions.fold)
                }
                switch hingeKind {
                case .inline(let enabled):
                    SimulatorHingeControl(model: hinge, hinge: state.hinge, enabled: enabled, fold: actions.fold)
                        .padding(.leading, Spacing.xs)
                case .popover(let enabled):
                    SimulatorIconButton(systemImage: SimulatorBottomBarModel.hingeSystemImage,
                                        title: SimulatorHingeControl.title,
                                        id: SimulatorBottomBarModel.hingeIdentifier, enabled: enabled, width: model.iconWidth) {
                        showsHinge.toggle()
                    }
                    .accessibilityValue(showsHinge ? Text(verbatim: "shown") : Text(verbatim: "hidden"))
                    .popover(isPresented: $showsHinge, opening: .top) {
                        SimulatorHingeControl(model: hinge, hinge: state.hinge, enabled: enabled, fold: actions.fold)
                            .padding(Spacing.l)
                    }
                }
            }
        }
        .padding(.horizontal, dense ? Spacing.s : Spacing.m)
        .padding(.vertical, Spacing.xs)
        .glassEffect(in: .capsule)
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("simulator-bottom-bar")
        .onChange(of: SimulatorBottomBarModel.keepsHingePopover(pose: state.pose, layout: layout)) { _, keeps in
            if !keeps { showsHinge = false }
        }
        // Poses off (inline or popover): a pending step or a cut-off drag is dropped, never sent later.
        .onChange(of: state.pose) { _, pose in
            if !pose { hinge.reset() }
        }
    }

    private func perform(_ control: SimulatorBottomBarModel.Control) {
        switch control {
        case .home: actions.press(.home)
        case .lock: actions.press(.lock)
        case .rotate: actions.rotate()
        }
    }
}

extension SimulatorBottomBarModel.Control {
    var title: Text {
        switch self {
        case .home: Text("Home", bundle: #bundle)
        case .lock: Text("Lock", bundle: #bundle)
        case .rotate: Text("Rotate", bundle: #bundle)
        }
    }
}

/// An icon-only glass-bar button (top and bottom bars): `.help` (defaults to the title), accessibility label and id,
/// disabled unless `enabled`. Drawn as `BarSymbol`.
struct SimulatorIconButton: View {
    let systemImage: String
    let title: Text
    let id: String
    let enabled: Bool
    let help: Text?
    let width: CGFloat
    let action: @MainActor () -> Void

    init(systemImage: String, title: Text, id: String, enabled: Bool, help: Text? = nil, width: CGFloat = 28,
         action: @escaping @MainActor () -> Void) {
        self.systemImage = systemImage
        self.title = title
        self.id = id
        self.enabled = enabled
        self.help = help
        self.width = width
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage).font(BarSymbol.font).frame(width: width, height: 28).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .help(help ?? title)
        .accessibilityLabel(title)
        .accessibilityIdentifier(id)
    }
}
