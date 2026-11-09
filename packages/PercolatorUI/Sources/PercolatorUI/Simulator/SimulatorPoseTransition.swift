import Foundation
import Observation

/// How a simulator pose change (rotation) animates (#349): pure, AppKit-free.
enum SimulatorPoseTransition {
    /// The signed clockwise degrees to animate from one `orientationDegrees` to another: the shortest path (90 → +90,
    /// 270 → 0 = +90, 0 → 270 = -90), a half turn = +180 (continues in the direction of a clockwise step), same = 0.
    /// Positive = clockwise on screen (increasing `orientationDegrees`; the SwiftUI `rotationEffect` sign the device
    /// group turns by).
    /// Inputs are normalized mod 360 and snap to the nearest quarter (hostile values never trap).
    static func turn(from: Int, to: Int) -> Int {
        switch (quarters(to) - quarters(from) + 4) % 4 {
        case 1: 90
        case 2: 180
        case 3: -90
        default: 0
        }
    }

    /// Seconds a turn animates: 0 under Reduce Motion or without a turn, else `Motion.toggleDuration` (a half turn 1.5x).
    static func duration(reduceMotion: Bool, turn: Int) -> TimeInterval {
        guard turn != 0 else { return 0 }
        let base = Motion.toggleDuration(reduceMotion: reduceMotion)
        return abs(turn) >= 180 ? base * 1.5 : base
    }

    /// Quarter turns clockwise, 0...3.
    private static func quarters(_ degrees: Int) -> Int {
        let rounded = (Double(degrees) / 90).rounded()
        return Int(rounded.truncatingRemainder(dividingBy: 4) + 4) % 4
    }
}

/// True while a pose transition settles (#349): the input layer ignores touches then, so a tap never lands on the
/// moving picture. `begin` opens (or restarts) a window of `duration` seconds on the injected clock.
@MainActor @Observable final class SimulatorPoseSettling {
    private(set) var isSettling = false
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private let clock: any Clock<Duration>

    /// Longest window honored (a hostile duration never traps `Duration`).
    static let maxDuration: TimeInterval = 10

    init(clock: any Clock<Duration> = ContinuousClock()) {
        self.clock = clock
    }

    /// Settling until `duration` seconds pass; a newer call replaces the window. Zero, negative or non-finite = none.
    func begin(duration: TimeInterval) {
        cancel()
        guard duration.isFinite, duration > 0 else { return }
        isSettling = true
        let wait = Duration.seconds(min(duration, Self.maxDuration))
        task = Task { [weak self, clock] in
            do { try await clock.sleep(for: wait) } catch { return }
            guard let self, !Task.isCancelled else { return }
            task = nil
            isSettling = false
        }
    }

    /// Ends the window at once.
    func cancel() {
        task?.cancel()
        task = nil
        isSettling = false
    }

    isolated deinit {
        task?.cancel()
    }
}
