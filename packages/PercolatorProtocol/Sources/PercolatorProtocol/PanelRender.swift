import Foundation

/// The appearance a panel picture is drawn in. Added in 211 (#1427, ADR 0052).
public enum PanelPictureAppearance: String, Codable, Hashable, Sendable, CaseIterable {
    case light, dark
}

/// `PanelCheckParams.screenshot`: ask a connected Mac app to draw the checked tree (ADR 0052). Sizes are points; nil
/// reads the default, and the daemon clamps each to `sizeRange`. Added in 211 (#1427).
public struct PanelPictureRequest: Codable, Hashable, Sendable {
    public static let defaultWidth = 900
    public static let defaultHeight = 700
    /// The size range a picture is clamped to, per side.
    public static let sizeRange = 240...2400

    public var width: Int?
    public var height: Int?
    public var appearance: PanelPictureAppearance?

    public init(width: Int? = nil, height: Int? = nil, appearance: PanelPictureAppearance? = nil) {
        self.width = width
        self.height = height
        self.appearance = appearance
    }

    /// The width to draw: the asked one clamped, else the default.
    public var resolvedWidth: Int { Self.clamp(width ?? Self.defaultWidth) }
    /// The height to draw: the asked one clamped, else the default.
    public var resolvedHeight: Int { Self.clamp(height ?? Self.defaultHeight) }
    public var resolvedAppearance: PanelPictureAppearance { appearance ?? .light }

    private static func clamp(_ value: Int) -> Int { min(max(value, sizeRange.lowerBound), sizeRange.upperBound) }
}

/// The `panel.render` envelope (ADR 0052): the daemon asks one Mac app connection, and only it, to draw `tree` with
/// `state` as an inert panel tab (no selection, no action runs) at `width` x `height` points in `appearance`, then send
/// `panel.render.answer` with `token`. Never a hub event: no seq, never replayed. Added in 211 (#1427).
public struct PanelRender: Codable, Hashable, Sendable {
    public var token: String
    public var tree: PanelTree
    public var state: [String: JSONValue]?
    public var width: Int
    public var height: Int
    public var appearance: PanelPictureAppearance

    public init(
        token: String, tree: PanelTree, state: [String: JSONValue]? = nil, width: Int, height: Int, appearance: PanelPictureAppearance
    ) {
        self.token = token
        self.tree = tree
        self.state = state
        self.width = width
        self.height = height
        self.appearance = appearance
    }
}

extension PanelRender {
    private struct Undecoded: Decodable {
        struct Payload: Decodable { var token: String }
        var type: String
        var payload: Payload
    }

    /// The token of a `panel.render` frame this build can't decode whole (a newer daemon's appearance or tree), so the
    /// client can still answer it with an error instead of leaving the daemon to time out; nil for any other frame.
    public static func token(inUndecodable frame: Frame) -> String? {
        guard frame.kind == .control, let undecoded = try? Envelope.frameDecoder.decode(Undecoded.self, from: frame.payload),
              undecoded.type == "panel.render" else { return nil }
        return undecoded.payload.token
    }
}

/// `panel.render.answer`: a Mac app's answer to the `panel.render` it was sent (`token`): the PNG, or why it couldn't
/// draw. Person connections only; a token is accepted once, from the connection it went to. Answered `.accepted`.
/// Added in 211 (#1427).
public struct PanelRenderAnswerParams: Codable, Hashable, Sendable {
    /// The largest PNG an answer may carry (its base64 fits a frame).
    public static let maxPNGBytes = 8 * 1024 * 1024

    public var token: String
    public var png: Data?
    public var error: String?

    public init(token: String, png: Data? = nil, error: String? = nil) {
        self.token = token
        self.png = png
        self.error = error
    }
}
