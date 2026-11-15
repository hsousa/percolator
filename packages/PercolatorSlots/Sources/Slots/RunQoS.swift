import Darwin
import Foundation

/// The QoS a queued run's child gets (#686). `.utility` (opt-in, `XCSLOT_QOS=utility`) = a utility QoS clamp on the
/// whole tree (`taskpolicy -c utility`): smoother UI during whole test runs, but 1.4-2.5x slower builds and tests
/// (benchmark in `docs/internals/xcslot.md`), hence not the default. Never background: on Apple silicon it confines
/// work to the E-cores. `.default` = spawned as before (the caller's QoS, including any clamp it already runs under: a
/// descendant can't lift one).
public enum RunQoS: String, Sendable, Equatable {
    case utility
    case `default`

    public struct Decision: Sendable, Equatable {
        public var qos: RunQoS
        /// An `XCSLOT_QOS` value that was ignored (warn once).
        public var ignored: String?

        public init(qos: RunQoS, ignored: String?) {
            self.qos = qos
            self.ignored = ignored
        }
    }

    /// `prioritized` (an unexpired `xcslot prioritize` covered the ticket at admission: the session the person is in)
    /// keeps default; else `XCSLOT_QOS` (`utility` | `default`, any case, trimmed), unset/blank or invalid = default.
    public static func decide(environment: [String: String], prioritized: Bool) -> Decision {
        var requested = RunQoS.default
        var ignored: String?
        if let raw = environment["XCSLOT_QOS"], case let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
            if let value = RunQoS(rawValue: trimmed.lowercased()) {
                requested = value
            } else {
                ignored = raw
            }
        }
        return Decision(qos: prioritized ? .default : requested, ignored: ignored)
    }

    public static func invalidWarning(_ value: String) -> String {
        "xcslot: ignoring invalid XCSLOT_QOS '\(value)' (want utility or default), using default"
    }

    /// `applyUtility` returned false (the history record still says utility: only the main thread is).
    public static let clampUnavailableWarning = "xcslot: utility QoS clamp unavailable, only the main thread runs at utility"

    /// `taskpolicy -c utility` on spawn attributes: a utility QoS clamp on the new process, inherited by every
    /// descendant and covering every thread (a tool's own higher-QoS threads too). The clamp setter is not in the public
    /// SDK headers (exported by libsystem, what `taskpolicy` uses), so it is looked up at runtime; the main thread's QoS
    /// is also set to utility via the public call, all that applies if the lookup fails. Never background (E-cores only).
    /// Returns whether the clamp was set.
    public static func applyUtility(_ attributes: inout posix_spawnattr_t?) -> Bool {
        posix_spawnattr_set_qos_class_np(&attributes, QOS_CLASS_UTILITY)
        guard let setClamp = utilityClampSetter else { return false }
        return setClamp(&attributes, utilityClamp) == 0
    }

    typealias ClampSetter = @convention(c) (UnsafeMutablePointer<posix_spawnattr_t?>, UInt64) -> Int32
    /// `POSIX_SPAWN_PROC_CLAMP_UTILITY` (`spawn_private.h`; 2 would be background).
    static let utilityClamp: UInt64 = 1
    static let utilityClampSetter: ClampSetter? = {
        // RTLD_DEFAULT
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "posix_spawnattr_set_qos_clamp_np") else { return nil }
        return unsafeBitCast(symbol, to: ClampSetter.self)
    }()
}
