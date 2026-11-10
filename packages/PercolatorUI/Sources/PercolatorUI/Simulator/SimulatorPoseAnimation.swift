import Foundation
import PercolatorProtocol

/// What a simulator pose is for animation (#349): the picture's orientation, the lit screen of a foldable and the frame
/// drawn. A change of any of these (rotate, fold) eases; nothing else does. Pure, AppKit-free.
struct SimulatorPoseState: Equatable {
    var degrees: Int
    var litScreen: SimulatorFrameScreen?
    /// The frame drawn: the size-independent pick (`SimulatorFrameLayout.pickedFrameID`), so a size-only change (a zero
    /// layout pass, frames arriving after the attachment) never looks like a swap; nil while the frame is hidden.
    var activeFrameID: String?
    var showsFrame: Bool

    /// nil without a device state and an attachment: nothing to animate from yet (the first state, a reconnect).
    static func make(deviceState: SimulatorDeviceState?, hasAttachment: Bool, showsFrame: Bool) -> Self? {
        guard let deviceState, hasAttachment else { return nil }
        return Self(degrees: SimulatorSurfaceModel.pictureDegrees(deviceState), litScreen: deviceState.litScreen,
                    activeFrameID: showsFrame ? SimulatorSurfaceModel.pickedFrameID(deviceState) : nil, showsFrame: showsFrame)
    }
}

enum SimulatorPoseChange {
    /// Seconds the move from `from` to `to` animates (and the settle window lasts): 0 without a previous or new pose,
    /// when nothing changed, when only the frame was shown/hidden (the person's toggle animates by itself) and under
    /// Reduce Motion. A fold (lit screen change, #292: the fold animation already ran; screens carry their own turns,
    /// which snap) or a frame swap takes one toggle; a rotation `SimulatorPoseTransition.duration` of its turn.
    static func duration(from: SimulatorPoseState?, to: SimulatorPoseState?, reduceMotion: Bool) -> TimeInterval {
        guard let from, let to, from != to, from.showsFrame == to.showsFrame else { return 0 }
        let turn = SimulatorPoseTransition.turn(from: from.degrees, to: to.degrees)
        if turn != 0, from.litScreen == to.litScreen { return SimulatorPoseTransition.duration(reduceMotion: reduceMotion, turn: turn) }
        let changed = turn != 0 || from.litScreen != to.litScreen || from.activeFrameID != to.activeFrameID
        return changed ? Motion.toggleDuration(reduceMotion: reduceMotion) : 0
    }

    /// Seconds the device group's turn eases: `duration`, except a fold's turn snaps (0).
    static func turnDuration(from: SimulatorPoseState?, to: SimulatorPoseState?, reduceMotion: Bool) -> TimeInterval {
        guard let from, let to, from.litScreen == to.litScreen else { return 0 }
        return duration(from: from, to: to, reduceMotion: reduceMotion)
    }
}

extension SimulatorPoseSettling {
    /// `SimulatorSurface`'s `onChange(of: pose)` body: opens the settle window for the move from `old` to `new` (no
    /// window for a first state, an unchanged pose or Reduce Motion: any open one ends; a frame toggle only leaves an
    /// open one alone: a rotation may still be running) and returns the duration. Not called on first appearance or for unrelated state changes (`onChange` fires on a pose change only).
    @discardableResult
    func poseChanged(from old: SimulatorPoseState?, to new: SimulatorPoseState?, reduceMotion: Bool) -> TimeInterval {
        if let old, let new, old.showsFrame != new.showsFrame { return 0 }
        let duration = SimulatorPoseChange.duration(from: old, to: new, reduceMotion: reduceMotion)
        begin(duration: duration)
        return duration
    }

    /// The pose is still moving: the window is open, OR the body already shows a pose `settledPose` hasn't caught up
    /// with (the window opens one `onChange` pass after the first animated frame; input must not see that gap).
    /// The touch layer gates new pointer gestures on this.
    func isSettlingPose(settledPose: SimulatorPoseState?, pose: SimulatorPoseState?) -> Bool {
        Self.isSettlingPose(isSettling: isSettling, settledPose: settledPose, pose: pose)
    }

    nonisolated static func isSettlingPose(isSettling: Bool, settledPose: SimulatorPoseState?, pose: SimulatorPoseState?) -> Bool {
        isSettling || settledPose != pose
    }
}

/// The device group's cumulative clockwise angle (#349): each orientation change adds the signed shortest turn
/// (`SimulatorPoseTransition.turn`), so SwiftUI interpolates 270 -> 0 as +90 (never back through -270). Repeating a
/// rotation returns the same angle (safe to ask from `body`).
struct SimulatorRotationTracker {
    private(set) var last: Int?
    private(set) var angle = 0.0

    mutating func angle(for rotation: Int) -> Double {
        if let last, last != rotation {
            angle += Double(SimulatorPoseTransition.turn(from: last, to: rotation))
        } else if last == nil {
            angle = Double(rotation)
        }
        last = rotation
        return angle
    }
}
