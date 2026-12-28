import Foundation
import PercolatorProtocol

/// What to look up in a page (#1643, ADR 0069), the host's `element` args (`page_element.h` `ElementArgs`). A person's
/// action: never sent for a tool call. Points are fractions of the view.
enum BrowserElementLookup: Sendable, Equatable {
    struct Point: Sendable, Equatable {
        var x: Double
        var y: Double
    }

    /// `hover`: a newer hover lookup of the tab replaces it (the host answers this one `BrowserHostOp.superseded`).
    case point(x: Double, y: Double, hover: Bool)
    /// `BrowserPageElement.selector`, to find an element again.
    case selector([String])
    case parent(of: [String])
    /// The child under the point, else the first one shown.
    case child(of: [String], under: Point?)

    /// Exact key sets of the host's `ElementArgs`; points are clamped into the view here.
    func hostArgs() -> [String: String] {
        switch self {
        case .point(let x, let y, let hover):
            return Self.pointArgs(Point(x: x, y: y)).merging(hover ? ["hover": "true"] : [:]) { $1 }
        case .selector(let path):
            return ["selector": Self.json(path)]
        case .parent(let path):
            return ["selector": Self.json(path), "move": "parent"]
        case .child(let path, let point):
            return ["selector": Self.json(path), "move": "child"].merging(point.map(Self.pointArgs) ?? [:]) { $1 }
        }
    }

    private static func pointArgs(_ point: Point) -> [String: String] {
        func fraction(_ value: Double) -> String { BrowserHostInput.decimal(value.isFinite ? min(max(value, 0), 1) : 0) }
        return ["x": fraction(point.x), "y": fraction(point.y)]
    }

    private static func json(_ path: [String]) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        return (try? encoder.encode(path)).map { String(decoding: $0, as: UTF8.self) } ?? "[]"
    }
}

/// An element of a page, for a note. Page text: untrusted, already on one line and capped by the host, capped again here.
struct BrowserPageElement: Sendable, Equatable {
    // UTF-8 bytes, = host `kMaxElement…` (`hostCapsMatch`).
    static let maxURL = 8192
    static let maxHops = 16
    static let maxSelector = 1500
    static let maxTag = 64
    static let maxRole = 64
    static let maxLabel = 200
    static let maxText = 400
    static let maxHTML = 1200
    static let maxStyles = 32
    static let maxStyle = 200

    enum Field: String, Sendable {
        case filled, empty
        /// Only its label and what pins it are known.
        case password
    }

    /// One CSS selector per shadow root or frame entered; empty = can't be found again.
    var selector: [String]
    var tag: String
    var role: String
    var label: String
    var text: String
    var html: String
    /// Fractions of the view; outside 0...1 when scrolled away.
    var x: Double
    var y: Double
    var width: Double
    var height: Double
    var isShown: Bool
    /// Another site's frame, noted as a whole.
    var isForeignFrame: Bool
    /// In a form field: its value is never known.
    var field: Field?
    /// "name: value", non-default ones.
    var styles: [String]
}

/// The host's `element` answer: the page, and the element when there is one.
struct BrowserPageLookup: Sendable, Equatable {
    /// Without user and password; "" when unknown.
    var url: String
    /// The view and its scroll position, CSS px.
    var width: Double
    var height: Double
    var scrollX: Double
    var scrollY: Double
    var element: BrowserPageElement?

    /// nil = not an answer this daemon can use.
    init?(hostResult result: [String: String]) {
        guard let found = result["found"], found == "0" || found == "1",
              let width = Self.number(result["vw"]), let height = Self.number(result["vh"]), width >= 0, height >= 0,
              let scrollX = Self.number(result["sx"]), let scrollY = Self.number(result["sy"]) else { return nil }
        let url = result["url"] ?? ""
        self.url = url.utf8.count > BrowserPageElement.maxURL ? "" : url
        self.width = width
        self.height = height
        self.scrollX = scrollX
        self.scrollY = scrollY
        guard found == "1" else { return }
        guard let element = BrowserPageElement(hostResult: result) else { return nil }
        self.element = element
    }

    /// The host's number range (`kMaxElementNumber`).
    fileprivate static func number(_ text: String?) -> Double? {
        guard let value = text.flatMap(Double.init), abs(value) <= 1e9 else { return nil }
        return value
    }
}

extension BrowserPageElement {
    fileprivate init?(hostResult result: [String: String]) {
        guard let x = BrowserPageLookup.number(result["x"]), let y = BrowserPageLookup.number(result["y"]),
              let width = BrowserPageLookup.number(result["w"]), let height = BrowserPageLookup.number(result["h"]),
              width >= 0, height >= 0 else { return nil }
        func text(_ key: String, _ max: Int) -> String { HostCacheStore.truncated(result[key] ?? "", toBytes: max) }
        func list(_ key: String) -> [String] {
            (try? JSONDecoder().decode([String].self, from: Data((result[key] ?? "").utf8))) ?? []
        }
        // An unknown state counts as the strictest one.
        let field = (result["field"] ?? "").isEmpty ? nil : Field(rawValue: result["field"] ?? "") ?? .password
        let path = list("selector")
        let usable = path.count <= Self.maxHops && path.allSatisfy { !$0.isEmpty && $0.utf8.count <= Self.maxSelector }
        self.init(selector: usable ? path : [], tag: text("tag", Self.maxTag), role: text("role", Self.maxRole),
                  label: text("label", Self.maxLabel), text: field == nil ? text("text", Self.maxText) : "",
                  html: field == .password ? "" : text("html", Self.maxHTML), x: x, y: y, width: width, height: height,
                  isShown: result["shown"] == "1", isForeignFrame: result["frame"] == "1", field: field,
                  styles: field == .password ? [] : list("styles").prefix(Self.maxStyles).map { HostCacheStore.truncated($0, toBytes: Self.maxStyle) })
    }
}

/// The host's `capture` answer: the view as shown.
struct BrowserPageCapture: Sendable, Equatable {
    var type: String
    var data: Data

    init?(hostResult result: [String: String]) {
        guard let type = result["type"], type == "image/png" || type == "image/jpeg",
              let data = Data(base64Encoded: result["data"] ?? ""), !data.isEmpty else { return nil }
        self.type = type
        self.data = data
    }
}

extension BrowserHostRequest {
    static func element(tab: String, _ lookup: BrowserElementLookup) -> BrowserHostRequest {
        BrowserHostRequest(op: BrowserHostOp.element, tab: tab, args: lookup.hostArgs())
    }

    static func capture(tab: String, jpeg: Bool = false) -> BrowserHostRequest {
        BrowserHostRequest(op: BrowserHostOp.capture, tab: tab, args: jpeg ? ["format": "jpeg"] : [:])
    }
}
