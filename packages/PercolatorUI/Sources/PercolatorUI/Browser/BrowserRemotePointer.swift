import CoreGraphics
import PercolatorProtocol

/// Mouse and wheel input of the remote viewers both apps share (#317 Mac, #444 iOS). Positions are page fractions
/// (`BrowserVideoMapping`), pinned to 0...1; modifiers are `BrowserRemoteKeys` bits.
public enum BrowserRemotePointer {
    /// Moves carry clicks 0 (drags = a move with the held button); down/up clicks pinned to 1...3, a down/up with no
    /// button is a left one.
    public static func mouse(
        _ type: BrowserRemoteInput.MouseType, button: BrowserRemoteInput.Button, clicks: Int, at fraction: CGPoint, modifiers: Int
    ) -> BrowserRemoteInput {
        let count = type == .move ? 0 : min(max(clicks, 1), 3)
        return .mouse(.init(type: type, button: type == .move ? button : (button == .none ? .left : button),
                            x: pin(fraction.x), y: pin(fraction.y), clicks: count,
                            modifiers: modifiers & BrowserRemoteInput.maxModifiers))
    }

    /// `delta` = the page-fraction distance the content moves (AppKit's scrolling sign: positive = content moves
    /// down/right, as under a finger), flipped to CDP's (positive dy scrolls down) and clamped to +-`maxWheel`. Zero or
    /// non-finite: nil.
    public static func wheel(at fraction: CGPoint, delta: CGSize, modifiers: Int) -> BrowserRemoteInput? {
        guard delta.width.isFinite, delta.height.isFinite, delta.width != 0 || delta.height != 0 else { return nil }
        let limit = BrowserRemoteInput.maxWheel
        return .wheel(.init(x: pin(fraction.x), y: pin(fraction.y), dx: min(max(-Double(delta.width), -limit), limit),
                            dy: min(max(-Double(delta.height), -limit), limit), modifiers: modifiers & BrowserRemoteInput.maxModifiers))
    }

    static func pin(_ value: CGFloat) -> Double { value.isFinite ? min(max(Double(value), 0), 1) : 0 }
}
