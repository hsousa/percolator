import Foundation
import PercolatorProtocol

/// The iOS browser's bottom capsule (#1265): always the address row (back, forward, the address field, reload, ⋯), so
/// one tap on the address edits it; the page scrolling toward its end shrinks it to the host (minimized) until it
/// scrolls back or the page changes. Pure; the view draws `mode`.
public struct BrowserCapsule: Equatable, Sendable {
    public enum Mode: Equatable, Sendable { case minimized, expanded }

    /// Wheel travel in one direction (page fractions, as `BrowserRemoteInput.Wheel.dy`) before the capsule follows it.
    public static let scrollThreshold = 0.03
    /// The capsule's inset from the pane's sides and bottom: the agent composer's, so both bars sit on one line.
    public static let edgeInset = ComposerMetrics.capsulePadding

    public private(set) var mode: Mode
    /// Touches down on the page so far: each one takes the address field's focus away (the view follows the count).
    public private(set) var pageTouches = 0
    /// Signed wheel travel since the last direction change or state change.
    private var travel = 0.0

    public init(mode: Mode = .expanded) {
        self.mode = mode
    }

    /// What the minimized capsule names: a web page's host (no `www.`, with its port), a file's name, else the address
    /// as it is; nil for a blank tab.
    public static func title(url: String?) -> String? {
        guard !BrowserDaemonTabURL.isBlank(url), let url else { return nil }
        guard let components = URLComponents(string: url) else { return url }
        if components.scheme?.lowercased() == "file" {
            let name = (components.path as NSString).lastPathComponent
            return name.isEmpty || name == "/" ? url : name
        }
        guard var host = components.host, !host.isEmpty else { return url }
        if host.lowercased().hasPrefix("www.") { host.removeFirst(4) }
        return components.port.map { "\(host):\($0)" } ?? host
    }

    /// The person tapped the minimized capsule (or focused the field): the address row.
    public mutating func tap() {
        mode = .expanded
        travel = 0
    }

    /// The tab's URL changed (a dev server picked, a link followed): the new page shows at its top, so the row is back.
    public mutating func pageChanged() {
        mode = .expanded
        travel = 0
    }

    /// Input the page was sent: a touch down counts (`pageTouches`); a scroll past `scrollThreshold` toward the page's
    /// end minimizes the capsule, back toward its top restores the row.
    public mutating func pageInput(_ input: BrowserRemoteInput) {
        switch input {
        case .mouse(let mouse) where mouse.type == .down:
            pageTouches += 1
        case .wheel(let wheel) where wheel.dy.isFinite && wheel.dy != 0:
            scrolled(by: wheel.dy)
        default:
            break
        }
    }

    private mutating func scrolled(by dy: Double) {
        travel = (travel == 0 || (travel > 0) == (dy > 0)) ? travel + dy : dy
        guard abs(travel) >= Self.scrollThreshold else { return }
        let next: Mode = travel > 0 ? .minimized : .expanded
        if next != mode { mode = next }
        travel = 0
    }
}
