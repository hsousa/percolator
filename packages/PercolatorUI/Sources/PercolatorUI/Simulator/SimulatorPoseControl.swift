import SwiftUI

/// The hinge slider's state, shared by the bottom bar's pose buttons and its hinge control (inline or in the compact
/// popover) (#293, #353). Wraps `SimulatorPoseSlider` and the keyboard/VoiceOver debounce: a drag sends once on release;
/// steps (no drag) send once `commitDelay` after the last; `flush` (the control leaving: popover closed, layout changed)
/// sends a pending step at once; `reset` (poses turned off) drops it unsent. A pose button drops any pending value and
/// sends its own angle.
@MainActor @Observable final class SimulatorHingeModel {
    private(set) var slider = SimulatorPoseSlider()
    @ObservationIgnored private var commitTask: Task<Void, Never>?
    @ObservationIgnored private let clock: any Clock<Duration>

    /// The quiet time after a keyboard/VoiceOver step before its angle is sent.
    static let commitDelay: Duration = .milliseconds(400)

    init(clock: any Clock<Duration> = ContinuousClock()) {
        self.clock = clock
    }

    /// A debounced step waits to be sent.
    var hasPendingCommit: Bool { commitTask != nil }

    /// What the slider and readout show (`SimulatorPoseSlider.displayed`).
    func displayed(hinge: Double?) -> Double { slider.displayed(hinge: hinge) }

    /// A pose button: drops the pending value (no send for it) and sends the pose's angle once.
    func pick(_ pose: SimulatorPose, fold: @MainActor (Double) -> Void) {
        cancelCommit()
        slider.reset()
        fold(pose.angle)
    }

    /// `onEditingChanged(true)`: changes wait for the release.
    func beginDrag() {
        cancelCommit()
        slider.begin()
    }

    /// `onEditingChanged(false)`: the drag's angle, once.
    func endDrag(fold: @MainActor (Double) -> Void) {
        cancelCommit()
        commit(fold)
    }

    /// The slider's value changed; a step outside a drag is sent `commitDelay` after the last one.
    func change(_ angle: Double, fold: @escaping @MainActor (Double) -> Void) {
        guard slider.change(angle) else { return }
        cancelCommit()
        commitTask = Task { [weak self, clock] in
            do { try await clock.sleep(for: Self.commitDelay) } catch { return }
            guard let self, !Task.isCancelled else { return }
            commitTask = nil
            commit(fold)
        }
    }

    /// Sends a pending value now (the control is going away).
    func flush(fold: @MainActor (Double) -> Void) {
        cancelCommit()
        commit(fold)
    }

    /// Poses turned off (worker gone, no "fold"): drops the pending value and any drag and cancels the debounce, sending
    /// nothing. A drag cut off by the disabled slider (no release) no longer holds later steps back.
    func reset() {
        cancelCommit()
        slider.reset()
    }

    private func cancelCommit() {
        commitTask?.cancel()
        commitTask = nil
    }

    private func commit(_ fold: @MainActor (Double) -> Void) {
        if let angle = slider.commit() { fold(angle) }
    }
}

/// Closed / Half Open / Open (#353): the hinge's pose highlighted (and `.isSelected`), labels (no `.help`) when `labeled`,
/// icons with `.help` otherwise; accessibility label always; ids `pose.identifier`; each disabled unless its item is (`SimulatorToolbarState.pose`).
/// Buttons only send: the highlight moves when the daemon reports the hinge.
struct SimulatorPoseGroup: View {
    let poses: [SimulatorBottomBarModel.PoseItem]
    let labeled: Bool
    let iconWidth: CGFloat
    let pick: @MainActor (SimulatorPose) -> Void

    var body: some View {
        ForEach(poses, id: \.pose) { item in
            Button { pick(item.pose) } label: {
                Group {
                    if labeled {
                        Label { item.pose.title } icon: { Image(systemName: item.pose.systemImage) }
                            .labelStyle(.titleAndIcon)
                            .padding(.horizontal, Spacing.s)
                            .frame(height: 28)
                            .font(.body.weight(.medium))
                    } else {
                        // Tooltip only when icon-only: a labelled button already shows its title.
                        Image(systemName: item.pose.systemImage).font(BarSymbol.font)
                            .frame(width: iconWidth, height: 28)
                            .help(item.pose.title)
                    }
                }
                .background(Capsule().fill(Color.accentColor.opacity(item.active ? 0.2 : 0)))
                .contentShape(.capsule)
            }
            .buttonStyle(.plain)
            .disabled(!item.enabled)
            .accessibilityLabel(item.pose.title)
            .accessibilityAddTraits(item.active ? .isSelected : [])
            .accessibilityIdentifier(item.pose.identifier)
        }
    }
}

/// The hinge slider (0...180, step 1, a11y value = whole degrees, `simulator-pose-slider`) and its readout ("90°",
/// `simulator-pose-readout`), both showing `SimulatorHingeModel.displayed`. Fixed `width`; flushes a pending step when
/// it leaves while enabled (disabled: resets, sends nothing).
struct SimulatorHingeControl: View {
    let model: SimulatorHingeModel
    let hinge: Double?
    let enabled: Bool
    let fold: @MainActor (Double) -> Void

    static let width: CGFloat = 180
    private static let readoutWidth: CGFloat = 40

    /// The slider's label, also the compact bar's `simulator-pose-hinge` button title (one string).
    static var title: Text { Text("Hinge angle", bundle: #bundle) }

    var body: some View {
        let displayed = model.displayed(hinge: hinge)
        HStack(spacing: Spacing.s) {
            Slider(value: Binding(get: { displayed }, set: { model.change($0, fold: fold) }), in: 0...180, step: 1) {
                Self.title
            } onEditingChanged: { editing in
                if editing { model.beginDrag() } else { model.endDrag(fold: fold) }
            }
            .labelsHidden()
            .controlSize(.small)
            .disabled(!enabled)
            .accessibilityIdentifier("simulator-pose-slider")
            .accessibilityValue(Text(verbatim: String(Int(displayed.rounded()))))
            Text(verbatim: SimulatorPose.readout(displayed))
                .monospacedDigit()
                .frame(width: Self.readoutWidth, alignment: .trailing)
                .accessibilityIdentifier("simulator-pose-readout")
        }
        .frame(width: Self.width)
        .onDisappear { if enabled { model.flush(fold: fold) } else { model.reset() } }
    }
}

extension SimulatorPose {
    /// The pose's localized title.
    var title: Text {
        switch self {
        case .closed: Text("Closed", bundle: #bundle)
        case .half: Text("Half Open", bundle: #bundle)
        case .open: Text("Open", bundle: #bundle)
        }
    }
}
