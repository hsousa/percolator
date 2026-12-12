import CoreGraphics
import Foundation
import ImageIO
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// Opt-in (`PERCOLATOR_TEST_REAL_CHROME=1 scripts/test.sh PercolatorCore --filter RealDeviceChrome`): resolves real
/// device types against this Mac's Xcode dirs and writes the PNGs to `PERCOLATOR_TEST_CHROME_OUT` (default: a temp dir,
/// printed) for eyeballing.
@Suite(.timeLimit(.minutes(5)), .enabled(if: ProcessInfo.processInfo.environment["PERCOLATOR_TEST_REAL_CHROME"] == "1"))
struct RealDeviceChromeTests {
    @Test func iPhone17ProAndTheDuoResolveAgainstXcode() async throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let out = ProcessInfo.processInfo.environment["PERCOLATOR_TEST_CHROME_OUT"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? temp.url
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let provider = DeviceChromeProvider(
            chromeRoot: DeviceChromeProvider.systemChromeRoot, deviceTypesRoot: DeviceChromeProvider.systemDeviceTypesRoot,
            cache: DeviceChromeCache(root: temp.url.appending(path: "cache")))
        let phone = await provider.frames(deviceType: "com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro", foldable: false)
        let main = try #require(phone.first)
        // 1206x2622 @3 = 402x874 pt; phone11 bezel 18; listed display radius 62.
        #expect(main.frame.screenRect.width == 402 && main.frame.screenRect.height == 874)
        #expect(main.frame.screenCornerRadius == 62)
        try main.png.write(to: out.appending(path: "iPhone-17-Pro-main.png"))
        let duo = await provider.frames(deviceType: "com.apple.CoreSimulator.SimDeviceType.iPhone-Duo", foldable: true)
        #expect(duo.map(\.frame.screen) == [.cover, .inner])
        for frame in duo { try frame.png.write(to: out.appending(path: "iPhone-Duo-\(frame.frame.screen.rawValue).png")) }
        for type in ["iPhone-SE-3rd-generation", "iPhone-11", "iPad-9th-generation", "iPad-Pro-13-inch-M5-12GB", "Apple-Watch-Series-11-46mm"] {
            let frames = await provider.frames(deviceType: "com.apple.CoreSimulator.SimDeviceType.\(type)", foldable: false)
            try frames.first?.png.write(to: out.appending(path: "\(type).png"))
            print("REALCHROME \(type) \(frames.map(\.frame))")
        }
        print("REALCHROME out=\(out.path) phone=\(main.frame) duo=\(duo.map(\.frame))")
    }
}

@Suite(.timeLimit(.minutes(1))) struct DeviceChromeProviderTests {
    private static func pixelSize(_ png: Data) -> (Int, Int)? {
        guard let source = CGImageSourceCreateWithData(png as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        return (image.width, image.height)
    }

    @Test func aFixtureDeviceTypeResolvesOneMainFrame() async throws {
        let fixture = try DeviceChromeFixture()
        defer { fixture.remove() }
        let rasterizer = CountingRasterizer()
        let frames = await fixture.provider(rasterizer: rasterizer).frames(deviceType: DeviceChromeFixture.phoneType, foldable: false)
        let resolved = try #require(frames.first)
        #expect(frames.count == 1)
        let frame = resolved.frame
        #expect(frame.screen == .main)
        #expect(frame.id.count == 16 && frame.id.allSatisfy(\.isHexDigit))
        #expect(frame.id == DeviceChromeProvider.frameID(resolved.png))
        // Screen 300x600 px @3 = 100x200 pt, bezel 10, padding 5 left/right.
        #expect(frame.imageWidth == 130 && frame.imageHeight == 220)
        #expect(frame.screenRect == SimulatorFrameRect(x: 15, y: 10, width: 100, height: 200))
        // No listed display radius: cornerRadiusX 30 - bezel 10.
        #expect(frame.screenCornerRadius == 20)
        // Malformed and image-less inputs dropped; the rest placed against their edges and drawn into the PNG.
        #expect(rasterizer.lastButtons == [CGRect(x: 1, y: 40, width: 8, height: 20), CGRect(x: 121, y: 50, width: 8, height: 20)])
        // The wire lists the pressable ones, in image points (#1371): volume-up, power = lock, each only where it shows
        // (drawn under the body, `onTop` false: the 4 pt sticking out past the body's x 5 and 125).
        #expect(frame.buttons == [
            SimulatorFrameButton(button: .volumeUp, rect: SimulatorFrameRect(x: 1, y: 40, width: 4, height: 20)),
            SimulatorFrameButton(button: .lock, rect: SimulatorFrameRect(x: 125, y: 50, width: 4, height: 20)),
        ])
        #expect(resolved.png.starts(with: [0x89, 0x50, 0x4E, 0x47]))
        let size = try #require(Self.pixelSize(resolved.png))
        #expect(size == (260, 440))
        // volume-up at 1.5 pt (outside the body, inside the padding) is drawn; the padding above it is clear.
        #expect(try Self.alpha(resolved.png, x: 3, y: 100) > 0)
        #expect(try Self.alpha(resolved.png, x: 3, y: 20) == 0)
    }

    /// A chrome without a composite (iPhone SE, iPads): the body is drawn from its eight slices.
    @Test func aChromeOfSlicesResolvesAndALostSliceDropsTheFrame() async throws {
        let fixture = try DeviceChromeFixture()
        defer { fixture.remove() }
        let resources = fixture.resources("fake15")
        let slices: [(key: String, width: Double, height: Double)] = [
            ("topLeft", 30, 30), ("top", 1, 10), ("topRight", 30, 30), ("right", 30, 1),
            ("bottomRight", 30, 30), ("bottom", 1, 10), ("bottomLeft", 30, 30), ("left", 30, 1),
        ]
        for slice in slices {
            try DeviceChromeFixture.pdf(width: slice.width, height: slice.height)
                .write(to: resources.appending(path: "\(slice.key).pdf"))
        }
        let names = slices.map { "\"\($0.key)\": \"\($0.key)\"" }.joined(separator: ", ")
        let manifest = DeviceChromeFixture.manifest("fake15").replacingOccurrences(of: "\"composite\": \"Composite\"", with: names)
        try Data(manifest.utf8).write(to: resources.appending(path: "chrome.json"))

        let frames = await fixture.provider().frames(deviceType: DeviceChromeFixture.phoneType, foldable: false)
        let resolved = try #require(frames.first)
        #expect(resolved.frame.screenRect == SimulatorFrameRect(x: 15, y: 10, width: 100, height: 200))
        // Body is x 5...125, y 0...220 pt (2x pixels): a corner and the middle of each edge are drawn, the screen is clear.
        for (x, y) in [(40, 10), (130, 4), (130, 436), (14, 220), (246, 220)] {
            #expect(try Self.alpha(resolved.png, x: x, y: y) > 0, "\(x),\(y)")
        }
        #expect(try Self.alpha(resolved.png, x: 130, y: 220) == 0)

        try FileManager.default.removeItem(at: resources.appending(path: "left.pdf"))
        #expect(await fixture.provider().frames(deviceType: DeviceChromeFixture.phoneType, foldable: false).isEmpty)
    }

    /// Reading Xcode's chrome files and drawing run on the daemon's I/O queue, never a cooperative-pool thread (#762).
    @Test func resolvingRunsOnTheIOQueue() async throws {
        let fixture = try DeviceChromeFixture()
        defer { fixture.remove() }
        let rasterizer = CountingRasterizer()
        let frames = await fixture.provider(rasterizer: rasterizer).frames(deviceType: DeviceChromeFixture.phoneType, foldable: false)
        #expect(frames.count == 1)
        #expect(rasterizer.lastQueueLabel == BlockingIO.queueLabel)
    }

    /// A button PDF over `maxPDFBytes` is never opened: the button is left out (like a missing one), the frame stays.
    @Test func anOversizeButtonPDFIsLeftOut() async throws {
        let fixture = try DeviceChromeFixture()
        defer { fixture.remove() }
        let button = fixture.resources("fake15").appending(path: "Btn.pdf")
        try (try Data(contentsOf: button) + Data(count: DeviceChromeProvider.maxPDFBytes)).write(to: button)
        let rasterizer = CountingRasterizer()
        let frames = await fixture.provider(rasterizer: rasterizer).frames(deviceType: DeviceChromeFixture.phoneType, foldable: false)
        let resolved = try #require(frames.first)
        #expect(rasterizer.lastButtons.isEmpty)
        #expect(try Self.alpha(resolved.png, x: 3, y: 100) == 0)
    }

    @Test func aBundleIsFoundByAliasAndByFolderName() async throws {
        let fixture = try DeviceChromeFixture()
        defer { fixture.remove() }
        let provider = fixture.provider()
        let alias = await provider.frames(deviceType: DeviceChromeFixture.duoAlias, foldable: false)
        #expect(alias.first?.frame.screenRect.width == 466)
        // No Info.plist: folder name; no displays: the profile's chrome + ScreenDimensionsCapability.
        let byName = await provider.frames(deviceType: DeviceChromeFixture.nameOnlyType, foldable: false)
        #expect(byName.first?.frame.screenRect == SimulatorFrameRect(x: 15, y: 10, width: 100, height: 200))
        #expect(await provider.frames(deviceType: "com.apple.CoreSimulator.SimDeviceType.Unknown", foldable: false).isEmpty)
    }

    @Test func aFoldableGetsACoverAndAnInnerFrame() async throws {
        let fixture = try DeviceChromeFixture()
        defer { fixture.remove() }
        let frames = await fixture.provider().frames(deviceType: DeviceChromeFixture.duoType, foldable: true).map(\.frame)
        #expect(frames.map(\.screen) == [.cover, .inner])
        #expect(frames.first?.screenRect == SimulatorFrameRect(x: 15, y: 10, width: 466, height: 678))
        #expect(frames.first?.screenCornerRadius == 59)
        #expect(frames.last?.screenRect == SimulatorFrameRect(x: 15, y: 10, width: 669, height: 951))
        #expect(frames.last?.screenCornerRadius == 55)
        #expect(frames.first?.id != frames.last?.id)
    }

    /// The cover's hinge-side corners are tighter: reported per corner, and the PNG's opening is cut that way.
    @Test func aCoverWithUnevenCornersIsCutAndReportedPerCorner() async throws {
        let fixture = try DeviceChromeFixture()
        defer { fixture.remove() }
        let frames = await fixture.provider().frames(deviceType: DeviceChromeFixture.duoType, foldable: true)
        let cover = try #require(frames.first)
        #expect(cover.frame.screenCornerRadii
            == SimulatorCornerRadii(topLeft: 8, topRight: 59, bottomLeft: 8, bottomRight: 59))
        #expect(frames.last?.frame.screenCornerRadii == nil)
        // 4 pt in from each screen corner (2x pixels): inside an 8 pt corner's opening, outside a 59 pt one's.
        let left = (15 + 4) * 2, right = (15 + 466 - 4) * 2
        let top = (10 + 4) * 2, bottom = (10 + 678 - 4) * 2
        for y in [top, bottom] {
            #expect(try Self.alpha(cover.png, x: left, y: y) == 0)
            #expect(try Self.alpha(cover.png, x: right, y: y) > 0)
        }
    }

    @Test func aFoldableTypeListingOneDisplayTakesTheInnerFromPhone14() async throws {
        let fixture = try DeviceChromeFixture()
        defer { fixture.remove() }
        let frames = await fixture.provider().frames(deviceType: DeviceChromeFixture.phoneType, foldable: true).map(\.frame)
        #expect(frames.map(\.screen) == [.cover, .inner])
        #expect(frames.last?.screenRect == SimulatorFrameRect(x: 15, y: 10, width: 669, height: 951))
    }

    enum Breakage: CaseIterable {
        case noChromeRoot, noManifest, corruptManifest, negativeSizing, noComposite, garbageComposite, oversizeComposite, noTypesRoot
    }

    @Test(arguments: Breakage.allCases)
    func anyMissingOrCorruptInputGivesNoFrames(_ breakage: Breakage) async throws {
        let fixture = try DeviceChromeFixture()
        defer { fixture.remove() }
        let resources = fixture.resources("fake15")
        let manager = FileManager.default
        switch breakage {
        case .noChromeRoot: try manager.removeItem(at: fixture.chromeRoot)
        case .noManifest: try manager.removeItem(at: resources.appending(path: "chrome.json"))
        case .corruptManifest: try Data("{ not json".utf8).write(to: resources.appending(path: "chrome.json"))
        case .negativeSizing:
            let broken = DeviceChromeFixture.manifest("fake15").replacingOccurrences(of: "\"leftWidth\": 10", with: "\"leftWidth\": -10")
            try Data(broken.utf8).write(to: resources.appending(path: "chrome.json"))
        case .noComposite: try manager.removeItem(at: resources.appending(path: "Composite.pdf"))
        case .garbageComposite: try Data("not a pdf".utf8).write(to: resources.appending(path: "Composite.pdf"))
        case .oversizeComposite:
            let composite = resources.appending(path: "Composite.pdf")
            try (try Data(contentsOf: composite) + Data(count: DeviceChromeProvider.maxPDFBytes)).write(to: composite)
        case .noTypesRoot: try manager.removeItem(at: fixture.typesRoot)
        }
        #expect(await fixture.provider().frames(deviceType: DeviceChromeFixture.phoneType, foldable: false).isEmpty)
        // A foldable's frames are all or nothing.
        #expect(await fixture.provider().frames(deviceType: DeviceChromeFixture.duoType, foldable: true).isEmpty)
    }

    @Test func aCachedPNGIsReusedAndACorruptOneIsRenderedAgain() async throws {
        let fixture = try DeviceChromeFixture()
        defer { fixture.remove() }
        let rasterizer = CountingRasterizer()
        let first = await fixture.provider(rasterizer: rasterizer).frames(deviceType: DeviceChromeFixture.phoneType, foldable: false)
        #expect(rasterizer.renders == 1)
        // A new provider over the same cache folder (a daemon restart) doesn't draw again.
        let second = await fixture.provider(rasterizer: rasterizer).frames(deviceType: DeviceChromeFixture.phoneType, foldable: false)
        #expect(rasterizer.renders == 1)
        #expect(second.map(\.frame) == first.map(\.frame))
        let entries = try FileManager.default.contentsOfDirectory(atPath: fixture.cacheRoot.path)
        let entry = try #require(entries.first)
        #expect(entries.count == 1)
        #expect(entry.hasPrefix("fake15-main-300x600-") && entry.hasSuffix("-2x.png"))
        // A truncated entry (bad PNG) is drawn again and replaced.
        let url = fixture.cacheRoot.appending(path: entry)
        try Data(try Data(contentsOf: url).prefix(40)).write(to: url)
        let third = await fixture.provider(rasterizer: rasterizer).frames(deviceType: DeviceChromeFixture.phoneType, foldable: false)
        #expect(rasterizer.renders == 2)
        #expect(third.map(\.frame) == first.map(\.frame))
        #expect(DeviceChromeCache.isPNG(try Data(contentsOf: url)))
    }

    @Test func aChangedChromeMissesTheCache() async throws {
        let fixture = try DeviceChromeFixture()
        defer { fixture.remove() }
        let rasterizer = CountingRasterizer()
        _ = await fixture.provider(rasterizer: rasterizer).frames(deviceType: DeviceChromeFixture.phoneType, foldable: false)
        let changed = DeviceChromeFixture.manifest("fake15").replacingOccurrences(of: "\"cornerRadiusX\": 30", with: "\"cornerRadiusX\": 31")
        try Data(changed.utf8).write(to: fixture.resources("fake15").appending(path: "chrome.json"))
        _ = await fixture.provider(rasterizer: rasterizer).frames(deviceType: DeviceChromeFixture.phoneType, foldable: false)
        #expect(rasterizer.renders == 2)
    }

    @Test func aChangedButtonPDFMissesTheCache() async throws {
        let fixture = try DeviceChromeFixture()
        defer { fixture.remove() }
        let rasterizer = CountingRasterizer()
        _ = await fixture.provider(rasterizer: rasterizer).frames(deviceType: DeviceChromeFixture.phoneType, foldable: false)
        let button = fixture.resources("fake15").appending(path: "Btn.pdf")
        // Same drawing and size, different bytes (a comment after %%EOF).
        try (try Data(contentsOf: button) + Data("\n% redrawn\n".utf8)).write(to: button)
        let before = try FileManager.default.contentsOfDirectory(atPath: fixture.cacheRoot.path)
        let frames = await fixture.provider(rasterizer: rasterizer).frames(deviceType: DeviceChromeFixture.phoneType, foldable: false)
        #expect(frames.count == 1 && rasterizer.lastButtons.count == 2)
        #expect(rasterizer.renders == 2)
        // The new render replaced the old entry (pruned on write).
        let after = try FileManager.default.contentsOfDirectory(atPath: fixture.cacheRoot.path)
        #expect(after.count == 1 && before.count == 1 && after != before)
        let a = DeviceChromeProvider.cacheName(chrome: "c", kind: .main, screen: Self.screen, inputs: [Data([1]), Data([2])])
        let b = DeviceChromeProvider.cacheName(chrome: "c", kind: .main, screen: Self.screen, inputs: [Data([1]), Data([3])])
        #expect(a != b)
    }

    /// A write deletes only its own superseded renders: same chrome, screen, size and scale with another fingerprint.
    @Test func aCacheWritePrunesOnlyTheEntriesItSupersedes() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let cache = DeviceChromeCache(root: temp.url)
        let fp = { (c: Character) in String(repeating: c, count: 16) }
        let old = "phone-11-main-1206x2622-\(fp("a"))-2x.png"
        let kept = [
            "phone-11-cover-1206x2622-\(fp("a"))-2x.png", "phone-11-main-1170x2532-\(fp("a"))-2x.png",
            "phone-main-1206x2622-\(fp("a"))-2x.png", "phone-11-main-1206x2622-\(fp("a"))-3x.png",
            "phone-11-main-1206x2622-notafingerprint-2x.png", "notes.txt",
        ]
        for name in [old] + kept { try Data([1]).write(to: temp.url.appending(path: name)) }
        let new = "phone-11-main-1206x2622-\(fp("b"))-2x.png"
        cache.write(Data([2]), name: new)
        let entries = Set(try FileManager.default.contentsOfDirectory(atPath: temp.url.path))
        #expect(entries == Set(kept + [new]))
    }

    private static let screen = DeviceTypeScreen(chrome: "c", pixelWidth: 300, pixelHeight: 600, scale: 3, cornerRadius: nil)

    /// Alpha of the PNG's pixel at (x, y) from the top-left (a bitmap context's first row in memory is the image's top).
    private static func alpha(_ png: Data, x: Int, y: Int) throws -> UInt8 {
        let source = try #require(CGImageSourceCreateWithData(png as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let context = try #require(CGContext(
            data: &pixels, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return pixels[(y * image.width + x) * 4 + 3]
    }

    @Test func theScreenOpeningIsTransparentAndTheBezelIsNot() async throws {
        let fixture = try DeviceChromeFixture()
        defer { fixture.remove() }
        let png = try #require(await fixture.provider().frames(deviceType: DeviceChromeFixture.phoneType, foldable: false).first?.png)
        // Screen (15,10,100,200) pt, radius 20, 2x. Centre.
        #expect(try Self.alpha(png, x: 130, y: 220) == 0)
        // Just inside the opening's top-left arc (23,18 pt), and just inside its straight edges.
        #expect(try Self.alpha(png, x: 46, y: 36) == 0)
        #expect(try Self.alpha(png, x: 32, y: 220) == 0)
        #expect(try Self.alpha(png, x: 130, y: 22) == 0)
        // Outside the arc but inside the screen rectangle (16.5,11.5 pt): still body.
        #expect(try Self.alpha(png, x: 33, y: 23) > 0)
        // Bezel (8,100 pt) and top bezel (65,5 pt).
        #expect(try Self.alpha(png, x: 16, y: 200) > 0)
        #expect(try Self.alpha(png, x: 130, y: 10) > 0)
    }

    @Test func aCanvasPastTheCapIsRefused() throws {
        let fixture = try DeviceChromeFixture()
        defer { fixture.remove() }
        func layout(width: Double) -> ChromeLayout {
            ChromeLayout(art: .composite(fixture.resources("fake15").appending(path: "Composite.pdf")), canvas: CGSize(width: width, height: 100),
                         body: CGRect(x: 0, y: 0, width: width, height: 100), capX: 32, capY: 32,
                         screen: CGRect(x: 10, y: 10, width: 50, height: 50), screenCornerRadius: 5, buttons: [])
        }
        #expect(ChromeRasterizer.maxCanvasPoints == 2048)
        #expect(ChromeRasterizer().png(layout(width: 2048)) != nil)
        #expect(ChromeRasterizer().png(layout(width: 2049)) == nil)
        #expect(ChromeRasterizer().png(layout(width: 100_000)) == nil)
    }

    @Test func aFailedRenderGivesNoFramesAndCachesNothing() async throws {
        struct Failing: ChromeRasterizing { func png(_ layout: ChromeLayout) -> Data? { nil } }
        let fixture = try DeviceChromeFixture()
        defer { fixture.remove() }
        #expect(await fixture.provider(rasterizer: Failing()).frames(deviceType: DeviceChromeFixture.phoneType, foldable: false).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: fixture.cacheRoot.path))
    }

    @Test(arguments: [
        ("com.apple.dt.devicekit.chrome.phone11", "phone11"), ("phone_2-b", "phone_2-b"),
        ("com.apple.dt.devicekit.chrome.../x", nil), ("com.apple.dt.devicekit.chrome.", nil), ("a/b", nil), ("..", nil),
    ] as [(String, String?)])
    func chromeNamesArePlainPathComponents(_ identifier: String, _ expected: String?) {
        #expect(DeviceTypeProfiles.chromeName(identifier) == expected)
    }

    /// Only the chrome inputs `simulator.button` can press reach the wire (#1371); action, mute, the watch's crown and
    /// side buttons and anything unknown stay drawn but inert.
    @Test(arguments: [
        ("home", SimulatorButton.home), ("power", .lock), ("volume-up", .volumeUp), ("volume-down", .volumeDown),
        ("action", nil), ("mute", nil), ("digital-crown", nil), ("side-button", nil), ("left-side-button", nil), ("Power", nil), ("", nil),
    ] as [(String, SimulatorButton?)])
    func chromeInputNamesMapToPressableButtons(_ name: String, _ expected: SimulatorButton?) {
        #expect(DeviceChromeProvider.pressable(name) == expected)
    }

    /// Both screens of a foldable carry the buttons drawn on them.
    @Test func aFoldablesFramesBothCarryTheirButtons() async throws {
        let fixture = try DeviceChromeFixture()
        defer { fixture.remove() }
        let frames = await fixture.provider().frames(deviceType: DeviceChromeFixture.duoType, foldable: true)
        #expect(frames.map(\.frame.screen) == [.cover, .inner])
        for resolved in frames { #expect(resolved.frame.buttons?.map(\.button) == [.volumeUp, .lock]) }
    }

    /// A button drawn under the body is clickable only where it sticks out; one drawn on top, all of it; one wholly under
    /// the body, nowhere.
    @Test func aButtonUnderTheBodyIsClickableWhereItShows() {
        let body = CGRect(x: 10, y: 10, width: 100, height: 200)
        let left = CGRect(x: 6, y: 50, width: 8, height: 30)
        #expect(DeviceChromeProvider.clickableRect(left, body: body, onTop: false) == CGRect(x: 6, y: 50, width: 4, height: 30))
        #expect(DeviceChromeProvider.clickableRect(left, body: body, onTop: true) == left)
        let right = CGRect(x: 106, y: 50, width: 8, height: 30)
        #expect(DeviceChromeProvider.clickableRect(right, body: body, onTop: false) == CGRect(x: 110, y: 50, width: 4, height: 30))
        let top = CGRect(x: 40, y: 4, width: 30, height: 8)
        #expect(DeviceChromeProvider.clickableRect(top, body: body, onTop: false) == CGRect(x: 40, y: 4, width: 30, height: 6))
        let bottom = CGRect(x: 40, y: 206, width: 30, height: 8)
        #expect(DeviceChromeProvider.clickableRect(bottom, body: body, onTop: false) == CGRect(x: 40, y: 210, width: 30, height: 4))
        #expect(DeviceChromeProvider.clickableRect(CGRect(x: 40, y: 40, width: 5, height: 5), body: body, onTop: false) == nil)
        #expect(DeviceChromeProvider.clickableRect(CGRect(x: 120, y: 40, width: 5, height: 5), body: body, onTop: false)
            == CGRect(x: 120, y: 40, width: 5, height: 5))
    }

    @Test func buttonAnchorsAndAlignments() throws {
        let body = CGRect(x: 10, y: 0, width: 100, height: 200)
        let size = CGSize(width: 6, height: 30)
        func input(_ anchor: String, _ align: String, _ x: Double, _ y: Double) throws -> ChromeManifest.Input {
            let json = #"{"name":"b","image":"B","anchor":"\#(anchor)","align":"\#(align)","offsets":{"normal":{"x":\#(x),"y":\#(y)}}}"#
            return try JSONDecoder().decode(ChromeManifest.Input.self, from: Data(json.utf8))
        }
        #expect(DeviceChromeProvider.buttonRect(try input("left", "leading", 4, 20), size: size, body: body)
            == CGRect(x: 8, y: 20, width: 6, height: 30))
        #expect(DeviceChromeProvider.buttonRect(try input("right", "trailing", -4, -20), size: size, body: body)
            == CGRect(x: 106, y: 150, width: 6, height: 30))
        #expect(DeviceChromeProvider.buttonRect(try input("top", "center", 0, 5), size: CGSize(width: 30, height: 6), body: body)
            == CGRect(x: 45, y: -1, width: 30, height: 6))
        #expect(DeviceChromeProvider.buttonRect(try input("bottom", "leading", 12, -3), size: CGSize(width: 30, height: 6), body: body)
            == CGRect(x: 22, y: 197, width: 30, height: 6))
        #expect(DeviceChromeProvider.buttonRect(try input("middle", "leading", 0, 0), size: size, body: body) == nil)
    }
}
