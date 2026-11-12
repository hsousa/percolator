import AppKit
import PercolatorProtocol

/// A step through the tab's history (#374): a mouse's back/forward button.
enum BrowserHistoryStep: Sendable, Equatable {
    case back, forward

    /// The tab has history that way (= the toolbar button is enabled); no tab = no.
    func isPossible(in tab: BrowserTab?) -> Bool {
        switch self {
        case .back: tab?.canGoBack == true
        case .forward: tab?.canGoForward == true
        }
    }
}

/// Native event fields → browser host input descriptions (#323). The host builds the NSEvent; anything it would refuse
/// (`BrowserHostInput`'s throwing inits mirror its policy) maps to nil and is not sent.
enum BrowserInputMapping {
    /// A mouse's back (`buttonNumber` 3) / forward (4) button; nil for the rest. These are never page buttons here: the
    /// viewer steps the tab's history (the toolbar's Back/Forward) on the up.
    static func historyStep(buttonNumber: Int) -> BrowserHistoryStep? {
        switch buttonNumber {
        case 3: .back
        case 4: .forward
        default: nil
        }
    }

    /// A navigation swipe event's `deltaX` (`NSEvent` type swipe: three-finger swipe, or a mouse utility's Back/Forward,
    /// e.g. SteerMouse): left (> 0.5) = back, right (< -0.5) = forward, as Chrome; else nil.
    static func historyStep(swipeDeltaX: CGFloat) -> BrowserHistoryStep? {
        if swipeDeltaX > 0.5 { return .back }
        if swipeDeltaX < -0.5 { return .forward }
        return nil
    }

    /// `NSEvent.buttonNumber` of an "other" mouse button that is a page button: only the middle one (2).
    static let middleButtonNumber = 2

    static func mods(_ flags: NSEvent.ModifierFlags) -> UInt8 {
        var mods: UInt8 = 0
        if flags.contains(.shift) { mods |= 1 }
        if flags.contains(.control) { mods |= 2 }
        if flags.contains(.option) { mods |= 4 }
        if flags.contains(.command) { mods |= 8 }
        if flags.contains(.capsLock) { mods |= BrowserHostInput.capsLock }
        return mods
    }

    /// A view point (bottom-left origin, the surface isn't flipped) as pane points with a top-left origin, pinned inside
    /// the pane (a drag past its edge; the host refuses negatives).
    static func panePoint(_ point: CGPoint, in size: CGSize) -> (x: Double, y: Double) {
        let x = min(max(Double(point.x), 0), Double(size.width))
        let y = min(max(Double(size.height - point.y), 0), Double(size.height))
        return (x, y)
    }

    static func mouse(
        _ phase: BrowserHostInput.MousePhase, button: BrowserHostInput.MouseButton, at point: CGPoint, in size: CGSize, clicks: Int,
        flags: NSEvent.ModifierFlags
    ) -> BrowserHostInput? {
        let (x, y) = panePoint(point, in: size)
        return try? .mouse(.init(phase: phase, button: button, x: x, y: y, clicks: min(max(clicks, 1), 3), mods: mods(flags)))
    }

    /// `dx`/`dy` = `scrollingDeltaX/Y`, sign kept (the host's convention). No mapped phase or momentum and either a
    /// may-begin (fingers down, nothing moved) or zero deltas (`.stationary`, an empty wheel event) has no host form: nil
    /// (it would reach the page as a zero-delta legacy wheel).
    static func scroll(
        at point: CGPoint, in size: CGSize, dx: CGFloat, dy: CGFloat, precise: Bool, phase: NSEvent.Phase, momentum: NSEvent.Phase,
        flags: NSEvent.ModifierFlags
    ) -> BrowserHostInput? {
        let mappedPhase = scrollPhase(phase)
        let mappedMomentum = momentumPhase(momentum)
        if mappedPhase == .none, mappedMomentum == .none, phase.contains(.mayBegin) || (dx == 0 && dy == 0) { return nil }
        let (x, y) = panePoint(point, in: size)
        return try? .scroll(.init(x: x, y: y, dx: Double(dx), dy: Double(dy), precise: precise, momentum: mappedMomentum,
                                  phase: mappedPhase, mods: mods(flags)))
    }

    /// `NSEvent.magnification` (relative change, signed). A phase `NSEvent.Phase` has no host form for (may-begin,
    /// stationary, none) or a `change` that is zero/non-finite has nothing to apply: nil; a zero begin/end/cancel is kept
    /// (it brackets the gesture). Outside `minMagnification...maxMagnification` is clamped (the host refuses, never a sent
    /// event).
    static func magnify(
        at point: CGPoint, in size: CGSize, magnification: CGFloat, phase: NSEvent.Phase, flags: NSEvent.ModifierFlags
    ) -> BrowserHostInput? {
        guard let mapped = magnifyPhase(phase) else { return nil }
        let amount = Double(magnification)
        guard amount.isFinite, mapped != .change || amount != 0 else { return nil }
        let clamped = min(max(amount, BrowserHostInput.minMagnification), BrowserHostInput.maxMagnification)
        let (x, y) = panePoint(point, in: size)
        return try? .magnify(.init(x: x, y: y, magnification: clamped, phase: mapped, mods: mods(flags)))
    }

    private static func magnifyPhase(_ phase: NSEvent.Phase) -> BrowserHostInput.MagnifyPhase? {
        if phase.contains(.began) { return .begin }
        if phase.contains(.changed) { return .change }
        if phase.contains(.ended) { return .end }
        if phase.contains(.cancelled) { return .cancel }
        return nil
    }

    static func scrollPhase(_ phase: NSEvent.Phase) -> BrowserHostInput.ScrollPhase {
        if phase.contains(.began) { return .begin }
        if phase.contains(.changed) { return .change }
        if phase.contains(.ended) { return .end }
        if phase.contains(.cancelled) { return .cancel }
        return .none
    }

    static func momentumPhase(_ phase: NSEvent.Phase) -> BrowserHostInput.ScrollMomentum {
        if phase.contains(.began) { return .begin }
        if phase.contains(.changed) { return .change }
        if phase.contains(.ended) || phase.contains(.cancelled) { return .end }
        return .none
    }

    /// A key with the text input calls its `interpretKeyEvents` made (none recorded: no `calls`, Chromium handles the key
    /// raw). Characters the host refuses (Escape's U+001B, other controls, more than 16 bytes) are dropped: the key code
    /// carries the key. Modifier keys (`modifierKey`) and codes the host doesn't take: nil.
    static func key(
        down: Bool, code: UInt16, chars: String, charsIgnoring: String, flags: NSEvent.ModifierFlags, isRepeat: Bool,
        calls: [BrowserTextCall]?
    ) -> BrowserHostInput? {
        guard BrowserHostInput.isAllowedKeyCode(code), BrowserHostInput.modifierBit(code) == nil else { return nil }
        let recorded = calls.flatMap { $0.isEmpty ? nil : BrowserTextCall.json($0) }
        let mods = mods(flags)
        do {
            return .key(try .init(down: down, code: code, chars: chars, charsIgnoring: charsIgnoring, mods: mods, isRepeat: isRepeat,
                                  calls: recorded))
        } catch BrowserHostInputError.charsInvalid, BrowserHostInputError.charsTooLong {
            return try? .key(.init(down: down, code: code, mods: mods, isRepeat: isRepeat, calls: recorded))
        } catch {
            return nil
        }
    }

    /// A modifier key's `flagsChanged` (#373): down while its flag is set, as Chromium reads the same event (one ⇧ let go
    /// while the other is held is another down; Caps Lock is down when turned on). Fn and other codes: nil.
    static func modifierKey(code: UInt16, flags: NSEvent.ModifierFlags) -> BrowserHostInput? {
        guard let bit = BrowserHostInput.modifierBit(code) else { return nil }
        let mods = mods(flags)
        return try? .key(.init(down: mods & bit != 0, code: code, mods: mods))
    }

    /// Text input outside a key press (`input{type:text}`).
    static func text(_ calls: [BrowserTextCall]) -> BrowserHostInput? {
        guard !calls.isEmpty else { return nil }
        return try? .text(.init(calls: BrowserTextCall.json(calls)))
    }
}
