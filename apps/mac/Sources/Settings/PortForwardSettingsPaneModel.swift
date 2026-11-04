import Foundation
import PercolatorClient
import PercolatorProtocol

/// The fallback field's error (#278). An invalid commit puts the field back to the stored text and shows the error;
/// it clears as soon as the field differs from that text (the person edits), never on the revert itself, and a commit
/// of the unchanged text is a no-op (Return then blur keeps it).
struct FallbackErrorState: Equatable {
    private(set) var rejected: String?
    private var revertedTo: String?

    var isShown: Bool { rejected != nil }

    mutating func reject(_ text: String, revertedTo stored: String) {
        rejected = text
        revertedTo = stored
    }

    mutating func edited(to text: String) {
        guard isShown, text != revertedTo else { return }
        reset()
    }

    mutating func reset() {
        rejected = nil
        revertedTo = nil
    }
}

/// What Settings > General shows and stores for remote port forwarding (#278). Pure over a `UserDefaults`: an absent or
/// wrong-typed key shows the build's default (`PortForwardSettings.defaults(debug:)`), never registered defaults.
struct PortForwardSettingsPaneModel {
    enum FallbackOutcome: Equatable {
        case stored
        case invalid
    }

    let defaults: UserDefaults
    let debug: Bool

    init(defaults: UserDefaults = .standard, debug: Bool = PercolatorHome.isDebugBuild) {
        self.defaults = defaults
        self.debug = debug
    }

    private typealias Key = PortForwardSettings.Key

    private var buildDefaults: PortForwardSettings { .defaults(debug: debug) }

    var samePort: Bool { storedBool(Key.samePort) ?? buildDefaults.sameLocalPort }
    var autoForward: Bool { storedBool(Key.auto) ?? buildDefaults.autoForward }

    /// Stored text as is (junk included: the field shows what is stored), else empty (nothing denied by default).
    var deniedText: String { defaults.object(forKey: Key.denied) as? String ?? "" }

    /// Stored text, else the build's default range text (`""` = any free port).
    var fallbackText: String {
        if let text = defaults.object(forKey: Key.fallback) as? String { return text }
        guard let range = buildDefaults.fallback else { return "" }
        return "\(range.lowerBound)-\(range.upperBound)"
    }

    func setSamePort(_ value: Bool) { defaults.set(value, forKey: Key.samePort) }
    func setAutoForward(_ value: Bool) { defaults.set(value, forKey: Key.auto) }

    func commitDenied(_ text: String) {
        defaults.set(text.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Key.denied)
    }

    /// Blank stores `""` (any free port); a parseable range is stored trimmed; anything else is not stored.
    @discardableResult
    func commitFallback(_ text: String) -> FallbackOutcome {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.isEmpty || PortForwardSettings.parseFallback(trimmed) != nil else { return .invalid }
        defaults.set(trimmed, forKey: Key.fallback)
        return .stored
    }

    func restoreDefaults() {
        for key in [Key.samePort, Key.auto, Key.denied, Key.fallback] { defaults.removeObject(forKey: key) }
    }

    /// Only a real stored Bool counts (as `PortForwardSettings.load`).
    private func storedBool(_ key: String) -> Bool? {
        guard let number = defaults.object(forKey: key) as? NSNumber,
              CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
        return number.boolValue
    }
}
