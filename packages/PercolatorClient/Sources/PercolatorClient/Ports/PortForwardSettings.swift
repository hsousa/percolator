import Foundation
import PercolatorProtocol

/// A set of TCP ports given as text: `22, 5000-5100 8080`. Hostile or junk input never throws:
/// bad tokens are dropped, ranges are clamped to 1...65535 and normalised, at most 64 are kept.
public struct PortSet: Equatable, Sendable {
    public var ranges: [ClosedRange<UInt16>]

    static let maxRanges = 64

    public init(parsing text: String) {
        var parsed: [ClosedRange<UInt16>] = []
        for token in text.split(whereSeparator: { $0 == "," || $0.isWhitespace }) {
            guard parsed.count < Self.maxRanges else { break }
            guard let bounds = Self.bounds(token) else { continue }
            let low = max(bounds.lowerBound, 1)
            let high = min(bounds.upperBound, 65535)
            guard low <= high else { continue }
            parsed.append(UInt16(low)...UInt16(high))
        }
        ranges = parsed
    }

    public func contains(_ port: UInt16) -> Bool {
        ranges.contains { $0.contains(port) }
    }

    public var isEmpty: Bool { ranges.isEmpty }

    /// Normalised `a` or `a-b` bounds from one token, digits only. Values saturate at `saturation`
    /// so an absurdly long number cannot overflow; callers clamp further.
    static let saturation = 100_000

    static func bounds(_ token: Substring) -> ClosedRange<Int>? {
        let parts = token.split(separator: "-", omittingEmptySubsequences: false)
        switch parts.count {
        case 1:
            guard let value = number(parts[0]) else { return nil }
            return value...value
        case 2:
            guard let first = number(parts[0]), let second = number(parts[1]) else { return nil }
            return min(first, second)...max(first, second)
        default:
            return nil
        }
    }

    static func number(_ text: Substring) -> Int? {
        guard !text.isEmpty else { return nil }
        var value = 0
        for character in text {
            guard let digit = character.wholeNumberValue, character.isASCII else { return nil }
            value = min(value * 10 + digit, saturation)
        }
        return value
    }
}

public struct PortForwardSettings: Equatable, Sendable {
    /// Bind the remote port number on this Mac when it is free (otherwise fall back).
    public var sameLocalPort: Bool
    /// Forward a remote session's discovered ports while it has a browser tab open.
    public var autoForward: Bool
    /// Remote ports never forwarded under their own number and never auto-forwarded (a tab opening one still gets a
    /// fallback port). Auto-forward re-reads it at each refresh.
    public var denied: PortSet
    /// Local range used on fallback; nil means any free port.
    public var fallback: ClosedRange<UInt16>?

    public init(sameLocalPort: Bool, autoForward: Bool, denied: PortSet, fallback: ClosedRange<UInt16>?) {
        self.sameLocalPort = sameLocalPort
        self.autoForward = autoForward
        self.denied = denied
        self.fallback = fallback
    }

    public static func defaults(debug: Bool) -> Self {
        Self(
            sameLocalPort: !debug,
            autoForward: true,
            denied: PortSet(parsing: ""),
            fallback: debug ? 49200...49299 : nil
        )
    }

    /// Stored values first, then (debug builds only) environment overrides. A missing or mistyped
    /// stored value keeps the build's default; unparseable text keeps the build's default too.
    public static func load(
        _ defaults: UserDefaults = .standard,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        debug: Bool = PercolatorHome.isDebugBuild
    ) -> Self {
        var value = Self.defaults(debug: debug)
        if let stored = storedBool(defaults, Key.samePort) { value.sameLocalPort = stored }
        if let stored = storedBool(defaults, Key.auto) { value.autoForward = stored }
        if let text = defaults.object(forKey: Key.denied) as? String {
            value.denied = PortSet(parsing: text)
        }
        if let text = defaults.object(forKey: Key.fallback) as? String {
            applyFallback(text, to: &value.fallback)
        }
        if debug {
            switch environment[EnvKey.samePort] {
            case "1": value.sameLocalPort = true
            case "0": value.sameLocalPort = false
            default: break
            }
            if let text = environment[EnvKey.fallback] {
                applyFallback(text, to: &value.fallback)
            }
        }
        return value
    }

    /// One `a-b` or `a` token. Clamped to 1024...65535; reversed ranges normalised; nil when
    /// unparseable or entirely below 1024.
    public static func parseFallback(_ text: String) -> ClosedRange<UInt16>? {
        let tokens = text.split(whereSeparator: \.isWhitespace)
        guard tokens.count == 1, let bounds = PortSet.bounds(tokens[0]) else { return nil }
        let low = max(bounds.lowerBound, 1024)
        let high = min(bounds.upperBound, 65535)
        guard low <= high, low <= 65535 else { return nil }
        return UInt16(low)...UInt16(high)
    }

    public enum Key {
        public static let samePort = "portForward.samePort"
        public static let auto = "portForward.auto"
        public static let denied = "portForward.denied"
        public static let fallback = "portForward.fallbackRange"
    }

    enum EnvKey {
        static let samePort = "PERCOLATOR_PORT_FORWARD_SAME_PORT"
        static let fallback = "PERCOLATOR_PORT_FORWARD_FALLBACK_RANGE"
    }

    /// Blank text means "any port" (nil); otherwise a parseable range replaces the value and
    /// unparseable text leaves it alone.
    private static func applyFallback(_ text: String, to value: inout ClosedRange<UInt16>?) {
        if text.allSatisfy(\.isWhitespace) {
            value = nil
        } else if let range = parseFallback(text) {
            value = range
        }
    }

    /// Only a real stored Bool counts; a number or string under the key is a wrong type.
    private static func storedBool(_ defaults: UserDefaults, _ key: String) -> Bool? {
        guard let number = defaults.object(forKey: key) as? NSNumber,
              CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }
}
