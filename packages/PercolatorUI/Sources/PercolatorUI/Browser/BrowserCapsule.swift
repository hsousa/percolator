import Foundation
import PercolatorProtocol

/// The iOS browser's bottom capsule (#1265), Safari-style: collapsed it names the page's host, a tap expands it to the
/// address field with back, forward, reload and ⋯, and the page scrolling toward its end shrinks it (minimized) until
/// it scrolls back. Pure; the view draws `mode`.
public struct BrowserCapsule: Equatable, Sendable {
    public enum Mode: Equatable, Sendable { case minimized, collapsed, expanded }

    /// Wheel travel in one direction (page fractions, as `BrowserRemoteInput.Wheel.dy`) before the capsule follows it.
    public static let scrollThreshold = 0.03

    public private(set) var mode: Mode
    /// Signed wheel travel since the last direction change or state change.
    private var travel = 0.0

    public init(mode: Mode = .collapsed) {
        self.mode = mode
    }

    /// A new (blank) tab opens expanded, its address field focused (`BrowserDaemonTabURL.shouldFocusAddress`).
    public static func initial(for tab: BrowserTab?) -> BrowserCapsule {
        BrowserCapsule(mode: BrowserDaemonTabURL.shouldFocusAddress(tab) ? .expanded : .collapsed)
    }

    /// What the collapsed capsule names: a web page's host (no `www.`, with its port), a file's name, else the address
    /// as it is; nil for a blank tab (the capsule shows the field's prompt).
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

    /// The person tapped the capsule: the address row.
    public mutating func tap() {
        mode = .expanded
        travel = 0
    }

    /// Done with the address row (a submit, a menu action that leaves it): back to the host.
    public mutating func collapse() {
        if mode == .expanded { mode = .collapsed }
        travel = 0
    }

    /// The tab's URL changed (a dev server picked, a link followed): the new page shows at its top, so the capsule is
    /// back to the host, minimized or expanded alike, unless the person is typing in the address field.
    public mutating func pageChanged(editing: Bool) {
        guard !editing else { return }
        mode = .collapsed
        travel = 0
    }

    /// Input the page was sent: a touch down collapses the address row; a scroll past `scrollThreshold` toward the
    /// page's end minimizes the capsule, back toward its top restores it (never expands it).
    public mutating func pageInput(_ input: BrowserRemoteInput) {
        switch input {
        case .mouse(let mouse) where mouse.type == .down:
            collapse()
        case .wheel(let wheel) where wheel.dy.isFinite && wheel.dy != 0:
            scrolled(by: wheel.dy)
        default:
            break
        }
    }

    private mutating func scrolled(by dy: Double) {
        travel = (travel == 0 || (travel > 0) == (dy > 0)) ? travel + dy : dy
        guard abs(travel) >= Self.scrollThreshold else { return }
        let next: Mode = travel > 0 ? .minimized : .collapsed
        if next != mode { mode = next }
        travel = 0
    }
}
