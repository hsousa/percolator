#if os(macOS)
import AppKit
import PercolatorProtocol

/// The Mac's mouse as an iPad simulator's own pointer (#1544): it is where the mouse is, so nothing is captured. The
/// view says where each event lands on the device (nil = beside the picture).
@MainActor
final class SimulatorPointerInput {
    /// How long after the fingers lift (or the last momentum event) the scroll is over.
    static let coast: Duration = .milliseconds(100)
    /// The iPad draws its own.
    static let cursor = NSCursor(image: NSImage(size: NSSize(width: 1, height: 1), flipped: false) { _ in true }, hotSpot: .zero)

    var send: @MainActor (SimulatorPointerEvent) -> Void = { _ in }
    /// The bottom bar's Pointer is on and the picture takes input. On, the device gets its pointer at once: iPadOS needs a
    /// moment before it takes the first events.
    var isOn = false {
        didSet {
            guard isOn != oldValue else { return }
            if isOn { send(.begin) } else { end() }
        }
    }
    private(set) var buttons = 0

    private let clock: any Clock<Duration>
    private var isScrolling = false
    private var coasting: Task<Void, Never>?

    init(clock: any Clock<Duration> = ContinuousClock()) { self.clock = clock }

    func move(to point: CGPoint?) {
        guard isOn, let point else { return }
        send(.move(x: Double(point.x), y: Double(point.y)))
    }

    /// Goes to `point` first: a click that activates the window comes without a move. The release of a button pressed
    /// elsewhere is nothing.
    func button(_ button: Int, down: Bool, at point: CGPoint?) {
        guard isOn, !down || point != nil else { return }
        let next = down ? buttons | button : buttons & ~button
        guard next != buttons else { return }
        buttons = next
        move(to: point)
        send(.buttons(next))
    }

    /// A trackpad's momentum goes on as the same finger scroll, so the device coasts exactly as the Mac does: iPadOS
    /// ignores momentum sent as such. An event without a phase is a wheel's step.
    /// A new scroll starts over the picture only, and says where; a running one goes on wherever the mouse is.
    func scroll(dx: CGFloat, dy: CGFloat, phase: NSEvent.Phase, momentum: NSEvent.Phase, at point: CGPoint?) {
        guard isOn else { return }
        let moves = dx != 0 || dy != 0
        if phase.isEmpty, momentum.isEmpty {
            endScroll()
            if moves, let point {
                move(to: point)
                send(.scroll(dx: Double(dx), dy: Double(dy)))
            }
            return
        }
        // Fingers back on the trackpad stop the last scroll's momentum.
        if phase.contains(.began) || phase.contains(.mayBegin) { endScroll() }
        if moves, isScrolling {
            send(.scroll(dx: Double(dx), dy: Double(dy), phase: .changed))
        } else if moves, momentum.isEmpty, let point {
            move(to: point)
            send(.scroll(dx: Double(dx), dy: Double(dy), phase: .began))
            isScrolling = true
        }
        if !momentum.isDisjoint(with: [.ended, .cancelled]) {
            endScroll()
        } else if !phase.isDisjoint(with: [.ended, .cancelled]) || !momentum.isEmpty {
            endScrollSoon()
        }
    }

    /// The device loses its pointer, held buttons included. Still on, the next event brings it back.
    func end() {
        endScroll()
        buttons = 0
        send(.end)
    }

    private func endScroll() {
        coasting?.cancel()
        coasting = nil
        guard isScrolling else { return }
        isScrolling = false
        send(.scroll(dx: 0, dy: 0, phase: .ended))
    }

    private func endScrollSoon() {
        coasting?.cancel()
        guard isScrolling else { return }
        let clock = clock
        coasting = Task { [weak self] in
            guard (try? await clock.sleep(for: Self.coast)) != nil, !Task.isCancelled else { return }
            self?.endScroll()
        }
    }
}
#endif
