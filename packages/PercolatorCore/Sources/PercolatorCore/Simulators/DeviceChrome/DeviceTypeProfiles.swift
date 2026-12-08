import Foundation
import PercolatorProtocol

/// One screen of a device type, as CoreSimulator's device type bundle describes it (#351).
struct DeviceTypeScreen: Sendable, Hashable {
    /// Chrome bundle name (`phone11`), the `com.apple.dt.devicekit.chrome.` prefix stripped.
    let chrome: String
    let pixelWidth: Int
    let pixelHeight: Int
    let scale: Double
    /// The display's own corner radius (points, largest corner) when the bundle lists one.
    let cornerRadius: Double?
    /// All four, only when the bundle lists them and they differ (iPhone Duo's cover: 8 on the hinge side, 59 outside).
    var cornerRadii: SimulatorCornerRadii?

    var pointWidth: Double { Double(pixelWidth) / scale }
    var pointHeight: Double { Double(pixelHeight) / scale }
}

/// Reads `<root>/<Name>.simdevicetype` bundles (CoreSimulator `Profiles/DeviceTypes`). Verified on Xcode 27: the type id
/// (`com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro`) is the bundle's `Contents/Info.plist` `CFBundleIdentifier`
/// (some add `profile.plist` `aliases`, e.g. iPhone Duo `…SimDeviceType.V68`); `profile.plist` has `chromeIdentifier`
/// but no screen size; `capabilities.plist` `capabilities.displays[]` lists each integrated screen with its own
/// `chromeIdentifier`, `width`/`height` (px), `scale`, `cornerRadiusUL/UR/LL/LR` (points), and
/// `capabilities.ScreenDimensionsCapability.main-screen-{width,height,scale}` the main one. iPhone Duo: displays[0]
/// `primary` 1398x2034 phone15 (cover), displays[1] `primary-1` 2007x2853 phone14 (inner).
enum DeviceTypeProfiles {
    static let chromePrefix = "com.apple.dt.devicekit.chrome."
    private static let maxPlistBytes = 4 << 20

    /// The bundle for `id`: `CFBundleIdentifier` or a profile alias equal to it, else a bundle whose folder name matches
    /// the id's last component letters and digits only (`iPhone-17-Pro` ~ `iPhone 17 Pro`). Nil when none.
    static func bundle(for id: String, in root: URL) -> URL? {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: root.path) else { return nil }
        let bundles = names.filter { $0.hasSuffix(".simdevicetype") }.sorted().map { root.appending(path: $0, directoryHint: .isDirectory) }
        for bundle in bundles {
            let info = plist(bundle.appending(path: "Contents/Info.plist"))
            let profile = plist(bundle.appending(path: "Contents/Resources/profile.plist"))
            let aliases = profile?["aliases"] as? [String] ?? []
            if info?["CFBundleIdentifier"] as? String == id || aliases.contains(id) { return bundle }
        }
        let wanted = normalised(String(id.split(separator: ".").last ?? ""))
        guard !wanted.isEmpty else { return nil }
        return bundles.first { normalised($0.deletingPathExtension().lastPathComponent) == wanted }
    }

    /// Every integrated screen with a chrome, in the bundle's order; falls back to the profile's `chromeIdentifier` with
    /// `ScreenDimensionsCapability` (or `profile.plist` `mainScreenWidth/Height/Scale`). Empty when nothing usable.
    static func screens(of bundle: URL) -> [DeviceTypeScreen] {
        let resources = bundle.appending(path: "Contents/Resources")
        let profile = plist(resources.appending(path: "profile.plist")) ?? [:]
        let capabilities = plist(resources.appending(path: "capabilities.plist"))?["capabilities"] as? [String: Any] ?? [:]
        let displays = (capabilities["displays"] as? [[String: Any]] ?? []).compactMap { display -> DeviceTypeScreen? in
            guard display["displayType"] as? String == "integrated",
                  let chrome = chromeName(display["chromeIdentifier"] as? String) else { return nil }
            let radii = ["cornerRadiusUL", "cornerRadiusUR", "cornerRadiusLL", "cornerRadiusLR"].compactMap { number(display[$0]) }
            var parsed = screen(chrome: chrome, width: display["width"], height: display["height"], scale: display["scale"],
                                cornerRadius: radii.max())
            parsed?.cornerRadii = unevenRadii(radii)
            return parsed
        }
        if !displays.isEmpty { return displays }
        guard let chrome = chromeName(profile["chromeIdentifier"] as? String) else { return [] }
        let dimensions = capabilities["ScreenDimensionsCapability"] as? [String: Any] ?? [:]
        let main = screen(chrome: chrome, width: dimensions["main-screen-width"], height: dimensions["main-screen-height"],
                          scale: dimensions["main-screen-scale"], cornerRadius: nil)
            ?? screen(chrome: chrome, width: profile["mainScreenWidth"], height: profile["mainScreenHeight"],
                      scale: profile["mainScreenScale"], cornerRadius: nil)
        return main.map { [$0] } ?? []
    }

    /// `com.apple.dt.devicekit.chrome.phone11` -> `phone11`; nil unless the rest is 1-64 of `[A-Za-z0-9_-]` (a path
    /// component, never `..` or `/`).
    static func chromeName(_ identifier: String?) -> String? {
        guard let identifier else { return nil }
        let name = identifier.hasPrefix(chromePrefix) ? String(identifier.dropFirst(chromePrefix.count)) : identifier
        guard (1...64).contains(name.utf8.count),
              name.utf8.allSatisfy({ ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x41 && $0 <= 0x5A) || ($0 >= 0x61 && $0 <= 0x7A) || $0 == 0x2D || $0 == 0x5F })
        else { return nil }
        return name
    }

    private static func screen(chrome: String, width: Any?, height: Any?, scale: Any?, cornerRadius: Double?) -> DeviceTypeScreen? {
        guard let width = number(width), let height = number(height), let scale = number(scale),
              (1...20_000).contains(width), (1...20_000).contains(height), (0.5...8).contains(scale) else { return nil }
        let radius = cornerRadius.flatMap { $0.isFinite && $0 >= 0 && $0 < 10_000 ? $0 : nil }
        return DeviceTypeScreen(chrome: chrome, pixelWidth: Int(width), pixelHeight: Int(height), scale: scale, cornerRadius: radius)
    }

    /// `radii` in UL, UR, LL, LR order; nil unless all four are sane and not all the same.
    private static func unevenRadii(_ radii: [Double]) -> SimulatorCornerRadii? {
        guard radii.count == 4, radii.allSatisfy({ $0 >= 0 && $0 < 10_000 }), Set(radii).count > 1 else { return nil }
        return SimulatorCornerRadii(topLeft: radii[0], topRight: radii[1], bottomLeft: radii[2], bottomRight: radii[3])
    }

    private static func number(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber else { return nil }
        let double = number.doubleValue
        return double.isFinite ? double : nil
    }

    private static func normalised(_ name: String) -> String {
        String(name.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init))
    }

    static func plist(_ url: URL) -> [String: Any]? {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), values.isRegularFile == true,
              let size = values.fileSize, size <= maxPlistBytes, let data = try? Data(contentsOf: url) else { return nil }
        return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
    }
}
