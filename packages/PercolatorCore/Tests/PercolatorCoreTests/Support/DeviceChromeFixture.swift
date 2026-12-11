import CoreGraphics
import Foundation
import Synchronization
@testable import PercolatorCore

/// A synthetic Xcode device chrome + device type layout in a temp dir (#351), generated at test time (PDFs drawn with
/// CoreGraphics, plists/JSON written), shaped like the real `/Library/Developer/DeviceKit/Chrome` and
/// `/Library/Developer/CoreSimulator/Profiles/DeviceTypes` (verified on Xcode 27).
///
/// - `fake15` chrome: composite 120x220 pt, bezel 10 all round, devicePadding 5 left/right, `cornerRadiusX` 30, buttons
///   `volume-up` (left, leading, x 4 y 40, `Btn` 8x20) and `power` (right, leading, x -4 y 50).
/// - `phone14` chrome: same files (the foldable inner fallback).
/// - `Fake Phone.simdevicetype` = `…SimDeviceType.Fake-Phone`: one display 300x600 px @3 on fake15, no corner radii.
/// - `Fake Duo.simdevicetype` = `…SimDeviceType.Fake-Duo` (alias `…SimDeviceType.V99`): displays fake15 1398x2034 @3
///   (radii 8/59) and phone14 2007x2853 @3 (radius 55).
/// - `Name Only (2nd generation).simdevicetype`: no Info.plist (folder-name fallback), profile + ScreenDimensions only.
struct DeviceChromeFixture {
    static let phoneType = "com.apple.CoreSimulator.SimDeviceType.Fake-Phone"
    static let duoType = "com.apple.CoreSimulator.SimDeviceType.Fake-Duo"
    static let duoAlias = "com.apple.CoreSimulator.SimDeviceType.V99"
    static let nameOnlyType = "com.apple.CoreSimulator.SimDeviceType.Name-Only-2nd-generation"

    let temp: TempDir
    var chromeRoot: URL { temp.url.appending(path: "Chrome", directoryHint: .isDirectory) }
    var typesRoot: URL { temp.url.appending(path: "DeviceTypes", directoryHint: .isDirectory) }
    var cacheRoot: URL { temp.url.appending(path: "cache", directoryHint: .isDirectory) }

    func resources(_ chrome: String) -> URL {
        chromeRoot.appending(path: "\(chrome).devicechrome/Contents/Resources", directoryHint: .isDirectory)
    }

    init() throws {
        temp = try TempDir()
        for chrome in ["fake15", "phone14"] {
            let resources = resources(chrome)
            try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
            try Data(Self.manifest(chrome).utf8).write(to: resources.appending(path: "chrome.json"))
            try Self.pdf(width: 120, height: 220).write(to: resources.appending(path: "Composite.pdf"))
            try Self.pdf(width: 8, height: 20).write(to: resources.appending(path: "Btn.pdf"))
        }
        try writeType("Fake Phone", id: Self.phoneType, displays: [
            Self.display(chrome: "fake15", width: 300, height: 600, radii: nil),
        ])
        try writeType("Fake Duo", id: Self.duoType, aliases: [Self.duoAlias], displays: [
            Self.display(chrome: "fake15", width: 1398, height: 2034, radii: (8, 59)),
            Self.display(chrome: "phone14", width: 2007, height: 2853, radii: (55, 55)),
        ])
        try writeType("Name Only (2nd generation)", id: nil, displays: nil)
    }

    func remove() { temp.remove() }

    func provider(rasterizer: any ChromeRasterizing = ChromeRasterizer()) -> DeviceChromeProvider {
        DeviceChromeProvider(chromeRoot: chromeRoot, deviceTypesRoot: typesRoot, cache: DeviceChromeCache(root: cacheRoot),
                             rasterizer: rasterizer)
    }

    private func writeType(_ name: String, id: String?, aliases: [String] = [], displays: [[String: Any]]?) throws {
        let contents = typesRoot.appending(path: "\(name).simdevicetype/Contents", directoryHint: .isDirectory)
        let resources = contents.appending(path: "Resources", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        if let id { try Self.plist(["CFBundleIdentifier": id, "CFBundleName": name], to: contents.appending(path: "Info.plist")) }
        var profile: [String: Any] = ["chromeIdentifier": "com.apple.dt.devicekit.chrome.fake15", "modelIdentifier": "Fake1,1"]
        if !aliases.isEmpty { profile["aliases"] = aliases }
        try Self.plist(profile, to: resources.appending(path: "profile.plist"))
        var capabilities: [String: Any] = [
            "ScreenDimensionsCapability": ["main-screen-width": 300, "main-screen-height": 600, "main-screen-scale": 3],
        ]
        if let displays {
            capabilities["displays"] = displays + [["displayType": "tvOut", "deviceName": "external-0", "width": 720, "height": 480, "scale": 1]]
        }
        try Self.plist(["capabilities": capabilities], to: resources.appending(path: "capabilities.plist"))
    }

    private static func display(chrome: String, width: Int, height: Int, radii: (Int, Int)?) -> [String: Any] {
        var display: [String: Any] = [
            "displayType": "integrated", "chromeIdentifier": "com.apple.dt.devicekit.chrome.\(chrome)",
            "width": width, "height": height, "scale": 3,
        ]
        if let radii {
            display["cornerRadiusUL"] = radii.0; display["cornerRadiusLL"] = radii.0
            display["cornerRadiusUR"] = radii.1; display["cornerRadiusLR"] = radii.1
        }
        return display
    }

    private static func plist(_ value: [String: Any], to url: URL) throws {
        try PropertyListSerialization.data(fromPropertyList: value, format: .xml, options: 0).write(to: url)
    }

    static func manifest(_ chrome: String) -> String {
        """
        {
          "identifier": "com.apple.dt.devicekit.chrome.\(chrome)",
          "images": {
            "composite": "Composite", "screen": "Screen",
            "sizing": { "leftWidth": 10, "rightWidth": 10, "topHeight": 10, "bottomHeight": 10 },
            "devicePadding": { "top": 0, "left": 5, "bottom": 0, "right": 5 }
          },
          "paths": { "simpleOutsideBorder": { "cornerRadiusX": 30, "cornerRadiusY": 30 } },
          "inputs": [
            { "name": "volume-up", "image": "Btn", "anchor": "left", "align": "leading", "onTop": false,
              "offsets": { "normal": { "x": 4, "y": 40 }, "rollover": { "x": 0, "y": 40 } } },
            { "name": "power", "image": "Btn", "anchor": "right", "align": "leading", "onTop": false,
              "offsets": { "normal": { "x": -4, "y": 50 } } },
            { "name": "broken", "anchor": "left" },
            { "name": "missing-image", "image": "Nope", "anchor": "left", "offsets": { "normal": { "x": 1, "y": 1 } } }
          ]
        }
        """
    }

    /// A one-page PDF of `width`x`height` points filled grey with a black inset.
    static func pdf(width: Double, height: Double) -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: width, height: height)
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: &box, nil) else { return Data() }
        context.beginPDFPage(nil)
        context.setFillColor(CGColor(gray: 0.3, alpha: 1))
        context.fill(box)
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fill(box.insetBy(dx: min(4, width / 4), dy: min(4, height / 4)))
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }
}

/// `ChromeRasterizer` that counts renders and keeps the last layout's button rects (points, canvas space) and the dispatch
/// queue it ran on.
final class CountingRasterizer: ChromeRasterizing, Sendable {
    private let state = Mutex((renders: 0, buttons: [CGRect](), queue: ""))
    var renders: Int { state.withLock { $0.renders } }
    var lastButtons: [CGRect] { state.withLock { $0.buttons } }
    var lastQueueLabel: String { state.withLock { $0.queue } }
    func png(_ layout: ChromeLayout) -> Data? {
        let queue = currentQueueLabel()
        state.withLock { $0.renders += 1; $0.buttons = layout.buttons.map(\.rect); $0.queue = queue }
        return ChromeRasterizer().png(layout)
    }
}
