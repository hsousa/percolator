import CoreGraphics
import Foundation

/// One element of the `uiTree` reply: frame normalised 0…1 in the DISPLAYED orientation (the `touch` op's space),
/// clipped to the screen. `label`/`value`/`identifier` nil when empty (omitted from the JSON).
public struct UIElementSnapshot: Codable, Equatable, Sendable {
    public var role: String
    public var label: String?
    public var value: String?
    /// The app's `accessibilityIdentifier` (#1368).
    public var identifier: String?
    public var x: Double
    public var y: Double
    public var w: Double
    public var h: Double
    public var enabled: Bool

    public init(role: String, label: String?, value: String?, identifier: String? = nil, x: Double, y: Double, w: Double, h: Double,
                enabled: Bool) {
        self.role = role
        self.label = label
        self.value = value
        self.identifier = identifier
        self.x = x
        self.y = y
        self.w = w
        self.h = h
        self.enabled = enabled
    }
}

/// The frontmost app's elements, flattened in document order. `width`/`height` = the displayed screen in points.
public struct UITreeSnapshot: Equatable, Sendable {
    public var width: Int
    public var height: Int
    public var elements: [UIElementSnapshot]
    /// The app's name (its root's label); nil when it has none.
    public var app: String?

    public init(width: Int, height: Int, elements: [UIElementSnapshot], app: String? = nil) {
        self.width = width
        self.height = height
        self.elements = elements
        self.app = app
    }

    /// The reply's `result`: `{width, height, app?, elements: JSON array string}` (sorted keys, no escaped slashes).
    public var result: [String: String] {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        // Plain strings, finite doubles and bools only (the builder drops non-finite frames): cannot fail.
        let json = (try? encoder.encode(elements)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
        var result = ["width": String(width), "height": String(height), "elements": json]
        result["app"] = app
        return result
    }
}

public enum UITreeError: Error, Equatable, CustomStringConvertible {
    case unavailable(String)
    case noFrontmostApp
    case timedOut
    case cancelled

    public var description: String {
        switch self {
        case .unavailable(let why): "accessibility unavailable: \(why)"
        case .noFrontmostApp: "no frontmost app"
        case .timedOut: "accessibility timed out"
        case .cancelled: "cancelled"
        }
    }
}

/// What the builder reads from one accessibility element (the live one is an `AXPMacPlatformElement`; every read
/// may be an XPC round trip into the simulator). `frame` in the app's points, `role` the raw AX role (`AXButton`).
protocol AXNodeReading {
    var role: String { get }
    var label: String? { get }
    var value: String? { get }
    var identifier: String? { get }
    var frame: CGRect { get }
    var enabled: Bool { get }
    var children: [Self] { get }
}

/// Bounds on one walk: elements kept, nodes visited (each costs XPC round trips), depth.
struct UITreeLimits: Sendable, Equatable {
    var maxElements = 2000
    var maxVisited = 20000
    var maxDepth = 64
    /// Longer labels/values are cut to this many characters plus "…".
    var maxText = 500

    static let standard = UITreeLimits()
}

/// Where the app's points land on the displayed screen. The app's frame is in its interface orientation; clients
/// show the portrait framebuffer turned by the device orientation. An app that rotated with the device (its frame's
/// shape matches the displayed one) is already in displayed space; one that stayed portrait (Settings, the home
/// screen on iPhone) is mapped portrait → displayed. Upside down is assumed to stay portrait (iPhone never turns its
/// UI upside down; an iPad app that does is reported 180° off). `contentFollows` (#1255): `device` is the content's own
/// orientation (a foldable screen's `uiOrientation`), so frames are displayed already even when the root is the
/// unturned panel (the open Duo's inner screen: root 669x951, frames in 951x669).
struct ScreenGeometry: Equatable {
    let root: CGRect
    let device: DeviceOrientation
    let contentFollows: Bool

    var followsDevice: Bool {
        if contentFollows { return true }
        return switch device {
        case .portrait: true
        case .portraitUpsideDown: false
        case .landscapeLeft, .landscapeRight: root.width > root.height
        }
    }

    /// The displayed screen in points.
    var displayedSize: CGSize {
        let landscapeDevice = device == .landscapeLeft || device == .landscapeRight
        guard landscapeDevice else { return root.size }
        return CGSize(width: max(root.width, root.height), height: min(root.width, root.height))
    }

    /// `rect` (app points) → normalised displayed rect clipped to 0…1; nil when nothing of it is on screen.
    func normalise(_ rect: CGRect) -> CGRect? {
        guard [rect.minX, rect.minY, rect.width, rect.height].allSatisfy(\.isFinite), root.width > 0, root.height > 0
        else { return nil }
        // Following content is in displayed points; else the app's own (root) space, turned below.
        let space = followsDevice ? displayedSize : root.size
        var unit = CGRect(x: (rect.minX - root.minX) / space.width, y: (rect.minY - root.minY) / space.height,
                          width: rect.width / space.width, height: rect.height / space.height).standardized
        if !followsDevice {
            let a = CoordinateMapper.unmap(u: unit.minX, v: unit.minY, orientation: device)
            let b = CoordinateMapper.unmap(u: unit.maxX, v: unit.maxY, orientation: device)
            unit = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
        }
        let clipped = unit.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard !clipped.isNull, clipped.width > 0, clipped.height > 0 else { return nil }
        return clipped
    }
}

/// Flattens the frontmost app's accessibility tree into `UITreeSnapshot` (pure: the live walk runs it on its queue).
enum UITreeBuilder {
    /// Unlabelled elements of these roles without an identifier are layout containers: dropped, their children kept.
    static let containerRoles: Set<String> = ["AXGroup", "AXGenericElement", "AXUnknown", "AXLayoutArea", "AXScrollArea"]

    /// Depth-first, document order. The root (the application) is the screen, not an element. Skips elements with
    /// nothing on screen and unlabelled containers (still descending into both). Stops quietly at `maxElements` or
    /// `maxVisited`; `shouldStop` (deadline/cancel, checked per node) throws `.timedOut`.
    static func build<Node: AXNodeReading>(
        root: Node, orientation: DeviceOrientation, contentFollows: Bool = false, limits: UITreeLimits = .standard,
        shouldStop: () -> Bool = { false }
    ) throws(UITreeError) -> UITreeSnapshot {
        let geometry = ScreenGeometry(root: root.frame, device: orientation, contentFollows: contentFollows)
        guard root.frame.width > 0, root.frame.height > 0, root.frame.width.isFinite, root.frame.height.isFinite else {
            throw .noFrontmostApp
        }
        var elements: [UIElementSnapshot] = []
        var visited = 0
        var stack: [(node: Node, depth: Int)] = root.children.reversed().map { ($0, 1) }
        while let (node, depth) = stack.popLast(), elements.count < limits.maxElements, visited < limits.maxVisited {
            if shouldStop() { throw .timedOut }
            visited += 1
            if let element = element(node, geometry: geometry, limits: limits) { elements.append(element) }
            if depth < limits.maxDepth { stack.append(contentsOf: node.children.reversed().map { ($0, depth + 1) }) }
        }
        let size = geometry.displayedSize
        return UITreeSnapshot(width: Int(size.width.rounded()), height: Int(size.height.rounded()), elements: elements,
                              app: text(root.label, limits))
    }

    private static func element<Node: AXNodeReading>(_ node: Node, geometry: ScreenGeometry, limits: UITreeLimits)
        -> UIElementSnapshot? {
        let label = text(node.label, limits), value = text(node.value, limits), identifier = text(node.identifier, limits)
        if label == nil, value == nil, identifier == nil, containerRoles.contains(node.role) { return nil }
        guard let frame = geometry.normalise(node.frame) else { return nil }
        return UIElementSnapshot(role: role(node.role), label: label, value: value, identifier: identifier, x: rounded(frame.minX),
                                 y: rounded(frame.minY), w: rounded(frame.width), h: rounded(frame.height),
                                 enabled: node.enabled)
    }

    /// `AXButton` → `Button`; empty → `Unknown`.
    static func role(_ raw: String) -> String {
        let name = raw.hasPrefix("AX") ? String(raw.dropFirst(2)) : raw
        return name.isEmpty ? "Unknown" : name
    }

    private static func text(_ raw: String?, _ limits: UITreeLimits) -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        return raw.count > limits.maxText ? String(raw.prefix(limits.maxText)) + "…" : raw
    }

    /// 4 decimals: ~0.1 pt on a 1000 pt screen, compact JSON.
    static func rounded(_ value: Double) -> Double { (value * 10_000).rounded() / 10_000 }
}
