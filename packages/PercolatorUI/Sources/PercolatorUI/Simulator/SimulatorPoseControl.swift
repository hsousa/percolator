import SwiftUI

/// The wide toolbar's Pose button (#293): a popover with Closed / Half Open / Open and a 0...180 slider that follows the
/// reported hinge and sends one fold per gesture (`SimulatorPosePopover`). Shown only on a foldable (`SimulatorToolbarState.foldable`), enabled by
/// `pose` (worker running with `fold`).
struct SimulatorPoseButton: View {
    let state: SimulatorToolbarState
    let fold: @MainActor (Double) -> Void
    @State private var shown = false

    var body: some View {
        Button { shown.toggle() } label: {
            Image(systemName: "rectangle.split.2x1").font(.body).frame(width: 28, height: 28).contentShape(.rect)
        }
        .buttonStyle(.borderless)
        .disabled(!state.pose)
        .help(Text("Pose", bundle: #bundle))
        .accessibilityLabel(Text("Pose", bundle: #bundle))
        .accessibilityIdentifier("simulator-pose")
        .popover(isPresented: $shown, arrowEdge: .bottom) { SimulatorPosePopover(hinge: state.hinge, fold: fold) }
        .onChange(of: state.pose) { _, enabled in
            if !enabled { shown = false }
        }
    }
}

/// The Pose popover: three pose buttons (the one the hinge sits on tinted) and the hinge slider. Buttons only send; the
/// slider shows `SimulatorPoseSlider.displayed(hinge:)` (a gesture's pending angle, else the daemon's hinge). A drag sends
/// once on release; keyboard/VoiceOver steps (no drag) send once `commitDelay` after the last step; closing the popover
/// sends a pending step at once.
struct SimulatorPosePopover: View {
    let hinge: Double?
    let fold: @MainActor (Double) -> Void
    @State private var slider = SimulatorPoseSlider()
    @State private var commitTask: Task<Void, Never>?

    /// The quiet time after a keyboard/VoiceOver step before its angle is sent.
    static let commitDelay: Duration = .milliseconds(400)

    var body: some View {
        let displayed = slider.displayed(hinge: hinge)
        VStack(alignment: .leading, spacing: Spacing.m) {
            HStack(spacing: Spacing.s) {
                ForEach(SimulatorPose.allCases, id: \.self) { pose in
                    Button {
                        commitTask?.cancel()
                        slider.reset()
                        fold(pose.angle)
                    } label: {
                        SimulatorPoseTitle(pose: pose)
                    }
                    .buttonStyle(.bordered)
                    .tint(SimulatorPose.nearest(hinge: hinge) == pose ? .accentColor : nil)
                    .accessibilityIdentifier(pose.identifier)
                }
            }
            HStack(spacing: Spacing.s) {
                Slider(value: Binding(get: { displayed }, set: change), in: 0...180, step: 1) {
                    Text("Hinge angle", bundle: #bundle)
                } onEditingChanged: { editing in
                    commitTask?.cancel()
                    if editing { slider.begin() } else { commit() }
                }
                .labelsHidden()
                .accessibilityIdentifier("simulator-pose-slider")
                .accessibilityValue(Text(verbatim: String(Int(displayed.rounded()))))
                Text(verbatim: SimulatorPose.readout(displayed))
                    .monospacedDigit()
                    .frame(width: 44, alignment: .trailing)
                    .accessibilityIdentifier("simulator-pose-readout")
            }
        }
        .padding(Spacing.l)
        .frame(width: 280)
        .onDisappear {
            commitTask?.cancel()
            commit()
        }
    }

    private func change(_ angle: Double) {
        guard slider.change(angle) else { return }
        commitTask?.cancel()
        commitTask = Task {
            try? await Task.sleep(for: Self.commitDelay)
            guard !Task.isCancelled else { return }
            commit()
        }
    }

    private func commit() {
        if let angle = slider.commit() { fold(angle) }
    }
}

/// A pose's localized title.
struct SimulatorPoseTitle: View {
    let pose: SimulatorPose

    var body: some View {
        switch pose {
        case .closed: Text("Closed", bundle: #bundle)
        case .half: Text("Half Open", bundle: #bundle)
        case .open: Text("Open", bundle: #bundle)
        }
    }
}

/// The compact overflow menu's Pose submenu (no slider in a menu: the three poses only; same ids). Each pose is a
/// Toggle on `nearest(hinge:) == pose`, so the hinge's pose gets the native checkmark (and reads as selected); choosing
/// any pose, the checked one included, sends its fold.
struct SimulatorPoseMenu: View {
    let state: SimulatorToolbarState
    let fold: @MainActor (Double) -> Void

    var body: some View {
        Menu {
            ForEach(SimulatorPose.allCases, id: \.self) { pose in
                Toggle(isOn: Binding(get: { SimulatorPose.nearest(hinge: state.hinge) == pose },
                                     set: { _ in fold(pose.angle) })) {
                    SimulatorPoseTitle(pose: pose)
                }
                .accessibilityIdentifier(pose.identifier)
            }
        } label: {
            Label { Text("Pose", bundle: #bundle) } icon: { Image(systemName: "rectangle.split.2x1") }
        }
        .disabled(!state.pose)
        .accessibilityIdentifier("simulator-pose")
    }
}
