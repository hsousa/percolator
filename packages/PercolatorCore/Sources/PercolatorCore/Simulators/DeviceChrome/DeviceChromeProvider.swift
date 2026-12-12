import CoreGraphics
import CryptoKit
import Foundation
import PercolatorProtocol

/// A frame's metadata and its PNG (`ChromeRasterizer.scale`x).
struct ResolvedFrame: Sendable, Hashable {
    let frame: SimulatorFrame
    let png: Data
}

protocol DeviceChromeResolving: Sendable {
    /// Frames for a device type id (e.g. "com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro"); empty when unavailable.
    /// `foldable`: `.cover` + `.inner`, else one `.main`.
    func frames(deviceType: String, foldable: Bool) async -> [ResolvedFrame]
}

/// No chrome (tests, and any `SimulatorService` built without one).
struct NoDeviceChrome: DeviceChromeResolving {
    func frames(deviceType: String, foldable: Bool) async -> [ResolvedFrame] { [] }
}

/// 2D device frames from Xcode's own assets (#351): the device type bundle (`DeviceTypeProfiles`) names each screen's
/// chrome and size, the chrome bundle (`<chromeRoot>/<chrome>.devicechrome/Contents/Resources/chrome.json` + PDFs) the
/// bezel. Any missing or corrupt input -> `[]` (never an error on the wire).
struct DeviceChromeProvider: DeviceChromeResolving {
    static let systemChromeRoot = URL(fileURLWithPath: "/Library/Developer/DeviceKit/Chrome", isDirectory: true)
    static let systemDeviceTypesRoot = URL(fileURLWithPath: "/Library/Developer/CoreSimulator/Profiles/DeviceTypes", isDirectory: true)
    /// Bumped when the drawing changes, so cached PNGs of an older drawing miss.
    static let renderVersion = 3
    /// Foldable inner screen when the device type lists only one display (`FoldTypes.swift`: screen 3, 2007x2853).
    static let fallbackInner = (chrome: "phone14", width: 2007, height: 2853)
    private static let maxManifestBytes = 1 << 20
    /// Composite and button PDFs larger than this are never opened (a composite → no frame, a button → left out).
    static let maxPDFBytes = 16 << 20

    let chromeRoot: URL
    let deviceTypesRoot: URL
    let cache: DeviceChromeCache
    let rasterizer: any ChromeRasterizing

    init(chromeRoot: URL, deviceTypesRoot: URL, cache: DeviceChromeCache, rasterizer: any ChromeRasterizing = ChromeRasterizer()) {
        self.chromeRoot = chromeRoot
        self.deviceTypesRoot = deviceTypesRoot
        self.cache = cache
        self.rasterizer = rasterizer
    }

    /// File I/O and drawing on the I/O queue (`BlockingIO`), off the caller's actor and the cooperative pool.
    func frames(deviceType: String, foldable: Bool) async -> [ResolvedFrame] {
        await BlockingIO.runToCompletion { self.resolveNow(deviceType: deviceType, foldable: foldable) }
    }

    func resolveNow(deviceType: String, foldable: Bool) -> [ResolvedFrame] {
        guard let bundle = DeviceTypeProfiles.bundle(for: deviceType, in: deviceTypesRoot) else { return [] }
        let screens = DeviceTypeProfiles.screens(of: bundle)
        guard let first = screens.first else { return [] }
        let wanted: [(SimulatorFrameScreen, DeviceTypeScreen)]
        if foldable {
            let inner = screens.count > 1 ? screens[1] : DeviceTypeScreen(
                chrome: Self.fallbackInner.chrome, pixelWidth: Self.fallbackInner.width, pixelHeight: Self.fallbackInner.height,
                scale: first.scale, cornerRadius: nil)
            wanted = [(.cover, first), (.inner, inner)]
        } else {
            wanted = [(.main, first)]
        }
        var frames: [ResolvedFrame] = []
        for (kind, screen) in wanted {
            guard let frame = frame(kind, screen: screen) else { return [] }
            frames.append(frame)
        }
        return frames
    }

    /// One frame: manifest + body art (composite, else every slice) required (read size-capped before the PDF is opened); a button whose PDF is
    /// missing, unreadable or over `maxPDFBytes` is left out (the frame is drawn without it).
    func frame(_ kind: SimulatorFrameScreen, screen: DeviceTypeScreen) -> ResolvedFrame? {
        let resources = chromeRoot.appending(path: "\(screen.chrome).devicechrome/Contents/Resources", directoryHint: .isDirectory)
        let manifestURL = resources.appending(path: "chrome.json")
        guard let manifestData = Self.read(manifestURL, max: Self.maxManifestBytes),
              let manifest = ChromeManifest.decode(manifestData),
              let art = Self.art(manifest.images, in: resources) else { return nil }
        var artData: [Data] = []
        for url in art.pdfs {
            guard let data = Self.read(url, max: Self.maxPDFBytes), let page = ChromeRasterizer.page(url),
                  ChromeRasterizer.size(of: page) != nil else { return nil }
            artData.append(data)
        }
        let geometry = Self.geometry(manifest: manifest, screen: screen, resources: resources, art: art)
        // Button PDFs count too: an Xcode update that redraws only a button must miss the cache.
        let buttonData = geometry.layout.buttons.map { Self.read($0.pdf, max: Self.maxPDFBytes) ?? Data() }
        let name = Self.cacheName(chrome: screen.chrome, kind: kind, screen: screen, inputs: [manifestData] + artData + buttonData)
        let png: Data
        if let cached = cache.read(name) {
            png = cached
        } else {
            guard let rendered = rasterizer.png(geometry.layout), DeviceChromeCache.isPNG(rendered) else { return nil }
            cache.write(rendered, name: name)
            png = rendered
        }
        let frame = SimulatorFrame(
            id: Self.frameID(png), screen: kind, imageWidth: geometry.layout.canvas.width, imageHeight: geometry.layout.canvas.height,
            screenRect: geometry.screenRect, screenCornerRadius: geometry.cornerRadius,
            screenCornerRadii: screen.cornerRadii, buttons: geometry.buttons)
        return ResolvedFrame(frame: frame, png: png)
    }

    struct Geometry {
        let layout: ChromeLayout
        let screenRect: SimulatorFrameRect
        let cornerRadius: Double
        /// The placed inputs `simulator.button` can press (`pressable`), at their drawn rects, in manifest order.
        let buttons: [SimulatorFrameButton]
    }

    /// Body = screen + `sizing` bezel, placed `devicePadding` in; the canvas grows to hold any button sticking out
    /// further. Buttons (`inputs`, image size from its PDF, rotation applied) sit against their `anchor` edge: left
    /// = right edge at body.minX + x, right = left edge at body.maxX + x, top = bottom edge at body.minY + y, bottom = top
    /// edge at body.maxY + y (phone11: 16 pt wide buttons at x 8/-8 stick out 8 pt each side, inside its 9 pt padding);
    /// along the edge `leading` = from the min edge + offset, `trailing` = far edge at max + offset, `center` = centred +
    /// offset. Corner radius: the display's own (capabilities.plist) when listed, else `cornerRadiusX` minus the
    /// smallest bezel (phone11: 80 - 18 = 62 = iPhone 17 Pro's listed 62).
    static func geometry(manifest: ChromeManifest, screen: DeviceTypeScreen, resources: URL, art: ChromeArt) -> Geometry {
        let sizing = manifest.images.sizing
        let padding = manifest.images.devicePadding ?? ChromeManifest.Edges()
        var body = CGRect(x: padding.left, y: padding.top, width: screen.pointWidth + sizing.leftWidth + sizing.rightWidth,
                          height: screen.pointHeight + sizing.topHeight + sizing.bottomHeight)
        var placed: [(pdf: URL, rect: CGRect, onTop: Bool, button: SimulatorButton?)] = []
        for input in manifest.inputs {
            guard let pdf = pdf(named: input.image, in: resources), fileSize(pdf).map({ $0 <= maxPDFBytes }) == true,
                  let page = ChromeRasterizer.page(pdf), let size = ChromeRasterizer.size(of: page),
                  let rect = buttonRect(input, size: size, body: body) else { continue }
            placed.append((pdf, rect, input.onTop ?? false, pressable(input.name)))
        }
        var canvas = CGRect(x: 0, y: 0, width: body.maxX + padding.right, height: body.maxY + padding.bottom)
        for button in placed { canvas = canvas.union(button.rect) }
        // Shift everything so the canvas starts at 0,0.
        let shift = CGPoint(x: -canvas.minX, y: -canvas.minY)
        body = body.offsetBy(dx: shift.x, dy: shift.y)
        let buttons = placed.map { ChromeLayout.Button(pdf: $0.pdf, rect: $0.rect.offsetBy(dx: shift.x, dy: shift.y), onTop: $0.onTop) }
        let screenRect = CGRect(x: body.minX + sizing.leftWidth, y: body.minY + sizing.topHeight,
                                width: screen.pointWidth, height: screen.pointHeight)
        let smallestBezel = min(sizing.leftWidth, sizing.rightWidth, sizing.topHeight, sizing.bottomHeight)
        let radius = screen.cornerRadius ?? max(0, manifest.bodyCornerRadius - smallestBezel)
        let capX = max(manifest.bodyCornerRadius, sizing.leftWidth, sizing.rightWidth) + 2
        let capY = max(manifest.bodyCornerRadius, sizing.topHeight, sizing.bottomHeight) + 2
        let layout = ChromeLayout(
            art: art, canvas: CGSize(width: canvas.width, height: canvas.height), body: body, capX: capX, capY: capY,
            screen: screenRect, screenCornerRadius: radius, screenCornerRadii: screen.cornerRadii, buttons: buttons)
        let named = zip(placed, buttons).compactMap { input, drawn -> SimulatorFrameButton? in
            guard let button = input.button, let visible = clickableRect(drawn.rect, body: body, onTop: drawn.onTop) else { return nil }
            return SimulatorFrameButton(button: button, rect: rect(visible))
        }
        return Geometry(layout: layout, screenRect: rect(screenRect), cornerRadius: radius, buttons: named)
    }

    /// The composite when the manifest names one (newer chromes list stub slices too), else the eight slices.
    static func art(_ images: ChromeManifest.Images, in resources: URL) -> ChromeArt? {
        if let composite = images.composite { return pdf(named: composite, in: resources).map(ChromeArt.composite) }
        guard let names = images.slices else { return nil }
        let urls = names.compactMap { pdf(named: $0, in: resources) }
        guard urls.count == names.count else { return nil }
        return .slices(ChromeSlices(
            topLeft: urls[0], top: urls[1], topRight: urls[2], right: urls[3],
            bottomRight: urls[4], bottom: urls[5], bottomLeft: urls[6], left: urls[7]))
    }

    /// The `simulator.button` a chrome input presses (#1371). Action, mute and the watch's crown and side buttons are
    /// drawn but not pressable: other HID pages (telephony, vendor) the simulator was never checked to accept, and the
    /// mute switch is a toggle whose position nothing tracks.
    static func pressable(_ name: String) -> SimulatorButton? {
        switch name {
        case "home": .home
        case "power": .lock
        case "volume-up": .volumeUp
        case "volume-down": .volumeDown
        default: nil
        }
    }

    /// Where a button can be clicked: all of it when drawn on top of the body, else only the part sticking out past the
    /// body edge it crosses (phone11: 8 of a 16 pt button); nil when it is wholly under the body.
    static func clickableRect(_ button: CGRect, body: CGRect, onTop: Bool) -> CGRect? {
        guard !onTop, button.intersects(body) else { return button }
        var visible = button
        if button.minX < body.minX {
            visible.size.width = body.minX - button.minX
        } else if button.maxX > body.maxX {
            visible = CGRect(x: body.maxX, y: button.minY, width: button.maxX - body.maxX, height: button.height)
        } else if button.minY < body.minY {
            visible.size.height = body.minY - button.minY
        } else if button.maxY > body.maxY {
            visible = CGRect(x: button.minX, y: body.maxY, width: button.width, height: button.maxY - body.maxY)
        } else {
            return nil
        }
        return visible
    }

    static func buttonRect(_ input: ChromeManifest.Input, size: CGSize, body: CGRect) -> CGRect? {
        let offset = input.offsets.normal
        guard offset.x.isFinite, offset.y.isFinite, abs(offset.x) < 10_000, abs(offset.y) < 10_000 else { return nil }
        func along(min: CGFloat, max: CGFloat, offset: CGFloat, length: CGFloat) -> CGFloat {
            switch input.align {
            case "trailing": max + offset - length
            case "center": (min + max) / 2 + offset - length / 2
            default: min + offset
            }
        }
        switch input.anchor {
        case "left":
            return CGRect(x: body.minX + offset.x - size.width, y: along(min: body.minY, max: body.maxY, offset: offset.y, length: size.height),
                          width: size.width, height: size.height)
        case "right":
            return CGRect(x: body.maxX + offset.x, y: along(min: body.minY, max: body.maxY, offset: offset.y, length: size.height),
                          width: size.width, height: size.height)
        case "top":
            return CGRect(x: along(min: body.minX, max: body.maxX, offset: offset.x, length: size.width), y: body.minY + offset.y - size.height,
                          width: size.width, height: size.height)
        case "bottom":
            return CGRect(x: along(min: body.minX, max: body.maxX, offset: offset.x, length: size.width), y: body.maxY + offset.y,
                          width: size.width, height: size.height)
        default:
            return nil
        }
    }

    /// `<chrome>-<screen>-<w>x<h>-<fingerprint>-2x.png`: the same chrome serves several screen sizes (phone11: iPhone 16
    /// Pro, 17 Pro, …), and the fingerprint (chrome.json + body and button PDF bytes + `renderVersion`) misses after an Xcode update.
    static func cacheName(chrome: String, kind: SimulatorFrameScreen, screen: DeviceTypeScreen, inputs: [Data]) -> String {
        var hasher = SHA256()
        hasher.update(data: Data("v\(renderVersion)|\(screen.scale)".utf8))
        for input in inputs { hasher.update(data: Data("\(input.count)|".utf8)); hasher.update(data: input) }
        let fingerprint = hasher.finalize().map { String(format: "%02x", $0) }.joined().prefix(16)
        return "\(chrome)-\(kind.rawValue)-\(screen.pixelWidth)x\(screen.pixelHeight)-\(fingerprint)-\(ChromeRasterizer.scale)x.png"
    }

    /// SHA-256 of the PNG, first 16 hex characters.
    static func frameID(_ png: Data) -> String {
        String(SHA256.hash(data: png).map { String(format: "%02x", $0) }.joined().prefix(16))
    }

    /// `<name>.pdf` in `resources` when `name` is a plain file name (no `/`, not `.`/`..`) of an existing regular file.
    static func pdf(named name: String, in resources: URL) -> URL? {
        guard !name.isEmpty, !name.contains("/"), name != ".", name != "..", name.utf8.count <= 128 else { return nil }
        let url = resources.appending(path: name + ".pdf")
        guard (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { return nil }
        return url
    }

    /// The bytes of a regular file of at most `max` bytes (checked before reading, and again on the bytes read).
    private static func read(_ url: URL, max: Int) -> Data? {
        guard let size = fileSize(url), size <= max, let data = try? Data(contentsOf: url), data.count <= max else { return nil }
        return data
    }

    /// A regular file's size; nil for anything else.
    private static func fileSize(_ url: URL) -> Int? {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), values.isRegularFile == true else { return nil }
        return values.fileSize
    }

    private static func rect(_ rect: CGRect) -> SimulatorFrameRect {
        SimulatorFrameRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height)
    }
}
