import Foundation

/// The simulator runtimes the active Xcode can run (#1065, ADR 0031): per platform, a runtime version up to its
/// simulator SDK's `MaximumDeploymentTarget` (else its `Version`), compared on major.minor. A platform whose SDK can't
/// be read has no limit (fail open: today's newest-installed choice). Plists only, never a process.
public struct SimRuntimeSupport: Sendable, Equatable {
    /// Platform (`iOS`, `tvOS`, `watchOS`, `xrOS`) -> the newest version it runs.
    public var maximum: [String: VersionKey]

    public init(maximum: [String: VersionKey]) { self.maximum = maximum }

    public static let any = SimRuntimeSupport(maximum: [:])

    /// `simctl`'s runtime platform -> the simulator SDK's folder name.
    static let sdks = ["iOS": "iPhoneSimulator", "tvOS": "AppleTVSimulator", "watchOS": "WatchSimulator", "xrOS": "XRSimulator"]

    public func supports(platform: String, version: String) -> Bool {
        guard let limit = maximum[platform == "visionOS" ? "xrOS" : platform] else { return true }
        return !Self.majorMinor(limit).lexicographicallyPrecedes(Self.majorMinor(SimEnsure.versionKey(version)))
    }

    /// The first two parts, a missing one 0 (`27` = `27.0`).
    static func majorMinor(_ key: VersionKey) -> [Int] {
        Array((key.parts + [0, 0]).prefix(2))
    }

    public func supports(_ runtime: SimCatalog.Runtime) -> Bool {
        supports(platform: runtime.platform, version: runtime.version.isEmpty ? runtime.identifier : runtime.version)
    }

    /// A device's runtime: its catalog entry, else the identifier alone.
    public func supports(runtimeID: String, in catalog: SimCatalog) -> Bool {
        catalog.runtimes.first { $0.identifier == runtimeID }.map { supports($0) } ?? supports(runtimeID: runtimeID)
    }

    /// From the identifier alone (`…SimRuntime.iOS-27-0`; no platform in it = iOS: private sims are).
    public func supports(runtimeID: String) -> Bool {
        var platform = "iOS"
        var version = runtimeID
        if let range = runtimeID.range(of: "SimRuntime.") {
            let rest = runtimeID[range.upperBound...]
            platform = String(rest.prefix { $0 != "-" })
            version = String(rest.drop { $0 != "-" })
        }
        return supports(platform: platform, version: version)
    }

    /// The SDKs of the Xcode at `developerDir` (`…/X.app/Contents/Developer`, or `…/X.app` as `xcrun` takes it); nil or
    /// unreadable = `.any`.
    public static func read(developerDir: String?) -> SimRuntimeSupport {
        guard var developerDir else { return .any }
        if developerDir.hasSuffix(".app") || developerDir.hasSuffix(".app/") {
            developerDir = (developerDir as NSString).appendingPathComponent("Contents/Developer")
        }
        var maximum: [String: VersionKey] = [:]
        for (platform, sdk) in sdks {
            let path = "\(developerDir)/Platforms/\(sdk).platform/Developer/SDKs/\(sdk).sdk/SDKSettings.plist"
            guard let data = FileManager.default.contents(atPath: path),
                  let settings = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
                  let text = settings["MaximumDeploymentTarget"] as? String ?? settings["Version"] as? String
            else { continue }
            let key = SimEnsure.versionKey(text)
            if !key.parts.isEmpty { maximum[platform] = key }
        }
        return SimRuntimeSupport(maximum: maximum)
    }

    /// `DEVELOPER_DIR` when set, else `selected`.
    public static func developerDir(environment: [String: String], selected: () -> String?) -> String? {
        if let explicit = environment[XcodeShimChoice.variable], !explicit.isEmpty { return explicit }
        return selected()
    }

    /// The Xcode `xcode-select` chose, as its link records it (no process).
    public static func selectedDeveloperDir() -> String? {
        try? FileManager.default.destinationOfSymbolicLink(atPath: "/var/db/xcode_select_link")
    }

    /// The active Xcode's support: `DEVELOPER_DIR`, else `xcode-select`'s.
    public static func active(environment: [String: String]) -> SimRuntimeSupport {
        read(developerDir: developerDir(environment: environment, selected: selectedDeveloperDir))
    }
}
