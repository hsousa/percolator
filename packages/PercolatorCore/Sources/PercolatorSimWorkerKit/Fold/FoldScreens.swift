import Foundation

/// The device side of a foldable: which screens exist, how bright each is, how each is oriented. Blocking calls (the
/// callers run them off the cooperative pool). The live one is `IOSurfaceFoldScreens`; tests script it.
public protocol FoldScreenProviding: Sendable {
    /// The CoreSimulator display API is present (no device access).
    func isAvailable(_ frameworks: LoadedFrameworks?) -> Bool
    /// Every display with a framebuffer; fewer than two = not foldable.
    func screens() throws -> [FoldScreen]
    func brightness(of screen: FoldScreen) throws -> Double
    /// The screen's content orientation, nil when unreadable.
    func orientation(of screen: FoldScreen) -> DeviceOrientation?
}

/// Lets the frame source follow the lit screen.
public protocol FrameDisplayChoosing: Sendable {
    /// The screen to capture; nil = the main-class display (single-screen devices and before the first look).
    func litScreenID() -> UInt32?
    /// Re-reads which screen is lit (throttled by the implementation). The frame source calls it before each capture,
    /// so a fold made OUTSIDE Percolator (Device Hub, another client) is followed without any fold op of ours.
    func followLitScreen() async
    /// Calls `onChange` (any thread, outside locks) whenever `litScreenID()` changes. nil = never changes.
    func addLitScreenObserver(_ onChange: @escaping @Sendable () -> Void) -> Int?
    func removeLitScreenObserver(_ token: Int)
}

extension FrameDisplayChoosing {
    public func followLitScreen() async {}
    public func addLitScreenObserver(_ onChange: @escaping @Sendable () -> Void) -> Int? { nil }
    public func removeLitScreenObserver(_ token: Int) {}
}
