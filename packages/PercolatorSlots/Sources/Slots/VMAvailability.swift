import Foundation

/// Whether this host can run tests in a VM: Tart plus a golden image of the active Xcode build. Pure; the probe that
/// gathers the inputs is in `Sources/xcslot`.
public enum VMAvailability: Equatable, Sendable {
    case available(image: String, xcodeBuild: String)
    case unavailable(String)

    /// Whether setting up (Tart, then an image) is what this host lacks; false for a probe that merely failed.
    public static func needsSetup(tart: String?, xcodeVersion: String?, tartList: String?) -> Bool {
        guard tart != nil else { return true }
        guard let build = xcodeVersion.flatMap(VMPlan.xcodeBuild), let tartList else { return false }
        return !VMPlan.localImages(tartList: tartList).contains(VMPlan.imagePrefix + build)
    }

    /// `tart` = the resolved binary (nil: none); `xcodeVersion` = `xcodebuild -version`'s output; `tartList` =
    /// `tart list`'s (nil: it failed).
    public static func decide(tart: String?, xcodeVersion: String?, tartList: String?) -> VMAvailability {
        guard tart != nil else { return .unavailable("tart not found (XCSLOT_TART or PATH)") }
        guard let build = xcodeVersion.flatMap(VMPlan.xcodeBuild) else {
            return .unavailable("cannot read the Xcode build (xcodebuild -version)")
        }
        guard let tartList else { return .unavailable("tart list failed") }
        let image = VMPlan.imagePrefix + build
        guard VMPlan.localImages(tartList: tartList).contains(image) else { return .unavailable("no image \(image) for this Mac's Xcode") }
        return .available(image: image, xcodeBuild: build)
    }
}
