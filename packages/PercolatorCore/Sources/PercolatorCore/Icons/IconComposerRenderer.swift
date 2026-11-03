import CoreGraphics
import Foundation
import ImageIO

/// An Icon Composer bundle rendered to PNG (#133).
struct RenderedIcon: Sendable {
    var png: Data
    /// `<path>:<newest mtime ms of icon.json and the drawn assets>:<PNG bytes>`, so a client refetches after an edit.
    var token: String
}

/// Renders an Icon Composer `.icon` bundle (`icon.json` + `Assets/`) to a 1024 px PNG (768, then 512 when that PNG is
/// over 1 MiB) with CoreGraphics, in Icon Composer's 1024 point space: the fill
/// (solid, linear or automatic gradient, else transparent), then each group's layers, first listed on top, at the
/// asset's pixel size times `position.scale`, moved by `position.translation-in-points` (y down), with `opacity`;
/// `hidden` skipped. Glass, specular, shadow, translucency, blend modes and per-appearance specializations are ignored
/// (a snapshot, not the system's rendering). Any failure, a fully transparent result or no side under 1 MiB is a failure.
struct IconComposerRenderer {
    static let side = 1024
    static let bundleExtension = "icon"
    static let manifestName = "icon.json"
    static let assetsName = "Assets"
    static let maxManifestBytes = 262_144
    static let maxAssetBytes = 16 * 1_048_576
    static let maxAssetPixels = 4096
    static let maxLayers = 64
    /// Per bundle: asset bytes read in all (each distinct asset once) and decoded pixels (width x height) in all.
    static let defaultMaxBundleBytes = 32 * 1_048_576
    static let defaultMaxBundlePixels = 2 * maxAssetPixels * maxAssetPixels
    /// Pixel sides tried in order until the PNG fits 1 MiB (detailed artwork can exceed it at 1024).
    static let defaultSides = [1024, 768, 512]

    let sides: [Int]
    let maxBundleBytes: Int
    let maxBundlePixels: Int

    init(sides: [Int] = Self.defaultSides, maxBundleBytes: Int = Self.defaultMaxBundleBytes, maxBundlePixels: Int = Self.defaultMaxBundlePixels) {
        self.sides = sides
        self.maxBundleBytes = maxBundleBytes
        self.maxBundlePixels = maxBundlePixels
    }

    /// The path names an Icon Composer bundle (`*.icon`, any case).
    static func isBundlePath(_ path: String) -> Bool {
        (path as NSString).pathExtension.lowercased() == bundleExtension
    }

    func render(_ path: String, repositoryRoot: URL) -> Result<RenderedIcon, IconImageRejection> {
        do {
            return .success(try renderOrThrow(path, repositoryRoot: repositoryRoot))
        } catch let rejection as IconImageRejection {
            return .failure(rejection)
        } catch {
            return .failure(IconImageRejection(reason: "couldn't be rendered"))
        }
    }

    private func renderOrThrow(_ path: String, repositoryRoot: URL) throws -> RenderedIcon {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.hasPrefix("~") else { throw Self.reject("must be relative to the repository root") }
        guard Self.isBundlePath(path) else { throw Self.reject("isn't an Icon Composer bundle") }
        let root = repositoryRoot.canonicalized
        let bundle = repositoryRoot.appending(path: path).canonicalized
        guard bundle.pathComponents.count > root.pathComponents.count, bundle.pathComponents.starts(with: root.pathComponents) else {
            throw Self.reject("is outside the repository")
        }
        // Canonical, so no component may be a symbolic link from here on.
        let directory = Self.open(bundle.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard directory >= 0 else { throw Self.reject("isn't an Icon Composer bundle") }
        defer { close(directory) }
        var newest = Date.distantPast
        guard let manifestData = Self.readFile(named: Self.manifestName, in: directory, max: Self.maxManifestBytes, newest: &newest),
              let manifest = (try? JSONSerialization.jsonObject(with: manifestData)) as? [String: Any],
              let groups = manifest["groups"] as? [[String: Any]] else {
            throw Self.reject("has no readable icon.json")
        }
        var assets = Assets(bundle: directory, maxBytes: maxBundleBytes, maxPixels: maxBundlePixels)
        defer { assets.close() }
        var layers: [Layer] = []
        // The first group and layer listed are on top: paint from the last.
        for group in groups.reversed() where group["hidden"] as? Bool != true {
            let groupOpacity = Self.number(group["opacity"]) ?? 1
            for layer in ((group["layers"] as? [[String: Any]]) ?? []).reversed() where layer["hidden"] as? Bool != true {
                guard layers.count < Self.maxLayers else { throw Self.reject("has too many layers") }
                guard let name = layer["image-name"] as? String else { continue }
                let image = try assets.image(named: name, newest: &newest)
                let opacity = groupOpacity * (Self.number(layer["opacity"]) ?? 1)
                layers.append(Layer(image: image, position: Self.position(layer["position"]), group: Self.position(group["position"]), opacity: opacity))
            }
        }
        let fill = Self.parseFill(manifest["fill"])
        for side in sides {
            // The canvas and its image are released before the next side.
            let png = try autoreleasepool { () throws -> Data in
                let context = try Self.canvas(side: side)
                // Drawn in Icon Composer's 1024 point space whatever the pixel side.
                context.scaleBy(x: Double(side) / Double(Self.side), y: Double(side) / Double(Self.side))
                Self.fill(context, fill)
                for layer in layers { Self.draw(layer, in: context) }
                guard Self.hasVisiblePixel(context), let image = context.makeImage(), let png = Self.encodePNG(image) else {
                    throw Self.reject("renders to nothing")
                }
                return png
            }
            guard png.count <= ConfigLoader.maxIconImageBytes else { continue }
            let millis = Int64((newest.timeIntervalSince1970 * 1000).rounded(.down))
            return RenderedIcon(png: png, token: "\(path):\(millis):\(png.count)")
        }
        throw Self.reject("renders larger than 1 MiB")
    }

    private struct Layer {
        var image: CGImage
        var position: Position
        var group: Position
        var opacity: Double
    }

    private static func reject(_ reason: String) -> IconImageRejection { IconImageRejection(reason: reason) }

    // MARK: Files

    /// The bundle's `Assets/` folder, opened once without following a symbolic link. Each distinct asset is read and
    /// decoded once (layers share the image) within the bundle's byte and pixel budget.
    private struct Assets {
        let bundle: Int32
        let maxBytes: Int
        let maxPixels: Int
        var descriptor: Int32 = -1
        var images: [String: CGImage] = [:]
        var bytes = 0
        var pixels = 0

        init(bundle: Int32, maxBytes: Int, maxPixels: Int) {
            self.bundle = bundle
            self.maxBytes = maxBytes
            self.maxPixels = maxPixels
        }

        /// One plain file name inside `Assets/` (no path, no symbolic link), decoded within the pixel bounds.
        mutating func image(named name: String, newest: inout Date) throws -> CGImage {
            guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains("\0") else {
                throw IconComposerRenderer.reject("names an asset outside Assets/")
            }
            if let cached = images[name] { return cached }
            if descriptor < 0 {
                descriptor = IconComposerRenderer.openAt(bundle, IconComposerRenderer.assetsName, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard descriptor >= 0 else { throw IconComposerRenderer.reject("has no Assets folder") }
            }
            guard let data = IconComposerRenderer.readFile(named: name, in: descriptor, max: IconComposerRenderer.maxAssetBytes, newest: &newest) else {
                throw IconComposerRenderer.reject("has a missing or unreadable asset \(name)")
            }
            bytes += data.count
            guard bytes <= maxBytes else { throw IconComposerRenderer.reject("has assets over the size budget") }
            guard let image = IconComposerRenderer.decode(data) else {
                throw IconComposerRenderer.reject("has a missing or unreadable asset \(name)")
            }
            pixels += image.width * image.height
            guard pixels <= maxPixels else { throw IconComposerRenderer.reject("has assets over the pixel budget") }
            images[name] = image
            return image
        }

        func close() { if descriptor >= 0 { Darwin.close(descriptor) } }
    }

    private static func open(_ path: String, _ flags: Int32) -> Int32 {
        var descriptor: Int32
        repeat { descriptor = Darwin.open(path, flags) } while descriptor < 0 && errno == EINTR
        return descriptor
    }

    private static func openAt(_ directory: Int32, _ name: String, _ flags: Int32) -> Int32 {
        var descriptor: Int32
        repeat { descriptor = openat(directory, name, flags) } while descriptor < 0 && errno == EINTR
        return descriptor
    }

    /// A regular file directly in `directory` (not a symbolic link, no blocking open), at most `max` bytes; its mtime
    /// raises `newest`.
    private static func readFile(named name: String, in directory: Int32, max: Int, newest: inout Date) -> Data? {
        let descriptor = openAt(directory, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        guard let data = IconImageStore.readRegular(descriptor: descriptor, max: max) else { return nil }
        var info = stat()
        if fstat(descriptor, &info) == 0 {
            let modified = Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec) + TimeInterval(info.st_mtimespec.tv_nsec) / 1e9)
            newest = Swift.max(newest, modified)
        }
        return data
    }

    private static func decode(_ data: Data) -> CGImage? {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, options) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int,
              (1...maxAssetPixels).contains(width), (1...maxAssetPixels).contains(height) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, options)
    }

    // MARK: Drawing

    private static let space = CGColorSpace(name: CGColorSpace.sRGB)

    private static func canvas(side: Int) throws -> CGContext {
        guard let space, let context = CGContext(
            data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw reject("couldn't be rendered") }
        context.interpolationQuality = .high
        return context
    }

    private struct Position {
        var scale: Double = 1
        /// Points from the center, y down.
        var x: Double = 0
        var y: Double = 0
    }

    private static func position(_ value: Any?) -> Position {
        guard let value = value as? [String: Any] else { return Position() }
        var position = Position()
        if let scale = number(value["scale"]), scale.isFinite, scale > 0 { position.scale = scale }
        if let translation = value["translation-in-points"] as? [Any], translation.count == 2,
           let x = number(translation[0]), let y = number(translation[1]), x.isFinite, y.isFinite {
            position.x = x
            position.y = y
        }
        return position
    }

    private static func number(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let double = number.doubleValue
        return double.isFinite ? double : nil
    }

    private static func draw(_ layer: Layer, in context: CGContext) {
        let center = Double(side) / 2
        context.saveGState()
        defer { context.restoreGState() }
        // CoreGraphics is y up: a translation down is a smaller y.
        context.translateBy(x: center + layer.group.x, y: center - layer.group.y)
        context.scaleBy(x: layer.group.scale, y: layer.group.scale)
        let width = Double(layer.image.width) * layer.position.scale
        let height = Double(layer.image.height) * layer.position.scale
        context.setAlpha(min(max(layer.opacity, 0), 1))
        context.draw(layer.image, in: CGRect(x: layer.position.x - width / 2, y: -layer.position.y - height / 2, width: width, height: height))
    }

    private enum Fill {
        case none
        case solid(CGColor)
        /// `start`/`end` in unit coordinates, y down.
        case gradient([CGColor], start: CGPoint, end: CGPoint)
    }

    private static func parseFill(_ value: Any?) -> Fill {
        guard let value = value as? [String: Any] else { return .none }
        if let solid = value["solid"] as? String {
            return color(solid).map(Fill.solid) ?? .none
        }
        if let base = value["automatic-gradient"] as? String {
            guard let color = color(base), let top = lighter(color) else { return .none }
            return .gradient([top, color], start: CGPoint(x: 0.5, y: 0), end: CGPoint(x: 0.5, y: 1))
        }
        if let stops = value["linear-gradient"] as? [String], stops.count >= 2 {
            let colors = stops.compactMap(color)
            guard colors.count == stops.count else { return .none }
            let orientation = value["orientation"] as? [String: Any]
            return .gradient(
                colors, start: unitPoint(orientation?["start"]) ?? CGPoint(x: 0.5, y: 0),
                end: unitPoint(orientation?["stop"]) ?? CGPoint(x: 0.5, y: 1))
        }
        return .none
    }

    private static func unitPoint(_ value: Any?) -> CGPoint? {
        guard let value = value as? [String: Any], let x = number(value["x"]), let y = number(value["y"]) else { return nil }
        return CGPoint(x: x, y: y)
    }

    /// `<space>:<components>` as Icon Composer writes it (`srgb`, `extended-srgb`, `display-p3`,
    /// `extended-display-p3`, `gray`, `extended-gray`; alpha last). Anything else is nil (a transparent fill).
    static func color(_ text: String) -> CGColor? {
        let parts = text.split(separator: ":", maxSplits: 1)
        guard parts.count == 2 else { return nil }
        let names: [String: CFString] = [
            "srgb": CGColorSpace.sRGB, "extended-srgb": CGColorSpace.extendedSRGB, "display-p3": CGColorSpace.displayP3,
            "extended-display-p3": CGColorSpace.extendedDisplayP3, "gray": CGColorSpace.genericGrayGamma2_2,
            "extended-gray": CGColorSpace.extendedGray
        ]
        guard let name = names[parts[0].lowercased()], let space = CGColorSpace(name: name) else { return nil }
        let components = parts[1].split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard components.count == space.numberOfComponents + 1, components.allSatisfy(\.isFinite) else { return nil }
        return CGColor(colorSpace: space, components: components.map { CGFloat($0) })
    }

    /// The top of an automatic gradient: the color a quarter of the way to white.
    private static func lighter(_ color: CGColor) -> CGColor? {
        guard let space = color.colorSpace, let components = color.components else { return nil }
        let lifted = components.enumerated().map { index, value in index == components.count - 1 ? value : value + (1 - value) * 0.25 }
        return CGColor(colorSpace: space, components: lifted)
    }

    private static func fill(_ context: CGContext, _ fill: Fill) {
        let bounds = CGRect(x: 0, y: 0, width: side, height: side)
        switch fill {
        case .none:
            return
        case .solid(let color):
            context.setFillColor(color)
            context.fill(bounds)
        case let .gradient(colors, start, end):
            guard let gradient = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: nil) else { return }
            let size = Double(side)
            context.drawLinearGradient(
                gradient, start: CGPoint(x: start.x * size, y: (1 - start.y) * size), end: CGPoint(x: end.x * size, y: (1 - end.y) * size),
                options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        }
    }

    private static func hasVisiblePixel(_ context: CGContext) -> Bool {
        guard let data = context.data else { return false }
        let bytes = data.bindMemory(to: UInt8.self, capacity: context.bytesPerRow * context.height)
        for row in 0..<context.height {
            let start = row * context.bytesPerRow
            for x in 0..<context.width where bytes[start + x * 4 + 3] != 0 { return true }
        }
        return false
    }

    private static func encodePNG(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }
}
