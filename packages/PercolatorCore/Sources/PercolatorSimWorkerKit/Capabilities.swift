import Foundation

/// One capability the worker may advertise and the check that decides it. Later tasks register theirs (framebuffer,
/// rotation, accessibility, axSettings, hid, keyboard, pointer) next to the ops that implement them.
public struct CapabilityProbe: Sendable {
    public let name: String
    public let check: @Sendable (LoadedFrameworks?) -> Bool

    public init(name: String, check: @escaping @Sendable (LoadedFrameworks?) -> Bool) {
        self.name = name
        self.check = check
    }
}

public enum Capabilities {
    /// Every name a worker may advertise.
    public static let names: Set<String> = ["framebuffer", "rotation", "accessibility", "axSettings", "hid", "keyboard", "fold", "pointer"]

    /// The names whose probe passes. `loader` runs once; a nil result (frameworks missing) is passed to every probe.
    public static func probe(
        loader: () -> LoadedFrameworks?, probes: [CapabilityProbe]
    ) -> Set<String> {
        let frameworks = loader()
        return Set(probes.filter { names.contains($0.name) && $0.check(frameworks) }.map(\.name))
    }
}
