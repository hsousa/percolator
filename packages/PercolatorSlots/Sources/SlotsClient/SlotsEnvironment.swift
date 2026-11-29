import Foundation

/// The environment variables a caller of `xcslot` sets (ADR 0030).
public enum SlotsEnvironment {
    /// The store's folder; unset = the default store.
    public static let home = "XCSLOT_HOME"
    /// `pid`: `status`, `watch` and `cancel` treat a ticket whose process lives as live (no flock).
    public static let liveness = "XCSLOT_LIVENESS"
    /// A checkout's identity for `sim …` and the shims (#1016); the daemon sets both on a session's launches.
    public static let checkout = "XCSLOT_CHECKOUT"
    public static let checkoutLabel = "XCSLOT_CHECKOUT_LABEL"
    public static let simIsolation = "XCSLOT_SIM_ISOLATION"
    /// The prefix of private simulator names (ADR 0030: each Percolator home sets its own).
    public static let simPrefix = "XCSLOT_SIM_PREFIX"

    /// The store `environment` names: `$XCSLOT_HOME/v1`, else `<defaultHostFolder>/v1`. Only for naming it to `xcslot`
    /// (`sim import --from`): what is inside is private to `xcslot`.
    public static func storeRoot(environment: [String: String]) -> URL {
        if let folder = environment[home], !folder.isEmpty {
            return URL(fileURLWithPath: folder, isDirectory: true).appending(path: "v1", directoryHint: .isDirectory)
        }
        return defaultHostFolder.appending(path: "v1", directoryHint: .isDirectory)
    }

    /// `~/Library/Application Support/xcslot`: the default store's folder.
    public static var defaultHostFolder: URL {
        FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Application Support/xcslot", directoryHint: .isDirectory)
    }
}
