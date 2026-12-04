import CoreGraphics
import Foundation
import ImageIO
import PercolatorProtocol
import Testing
import UniformTypeIdentifiers
@testable import PercolatorCore

/// #1255: simctl captures the screen as the app draws it, upright; clients, `uiTree` and touches use the picture turned
/// by the device (`orientation(udid:)`). A portrait capture of a screen shown turned (a portrait-only app on a turned
/// device: the closed Duo's cover after a rotate) is turned the same way, so a point read off the screenshot is the
/// point `simulator_tap` hits. A landscape capture already shows the turn (the app rotated with it).
@Suite(.timeLimit(.minutes(1))) struct SimulatorScreenshotTurnTests {
    static let udid = "6F1D2B3A-0000-4000-8000-000000000002"
    private let session = SessionID(host: HostID(rawValue: "h"), local: "s")
    private var device: SimulatorDeviceParams { SimulatorDeviceParams(sessionID: session, udid: Self.udid) }
    private var params: SimulatorScreenshotParams { SimulatorScreenshotParams(sessionID: session, udid: Self.udid, attachTo: nil) }

    /// A foldable whose lit screen the worker reports turned by `degrees`.
    private func foldable(degrees: Int, screen: String = "cover") async -> StubWorker {
        let worker = StubWorker(capabilities: ["hid", "rotation", "fold"])
        await worker.setReply("foldStatus", result: ["angle": "0.000", "screen": screen, "degrees": String(degrees)])
        return worker
    }

    private func shot(_ worker: StubWorker, capture: Data, keepsFullCapture: Bool = true) async throws -> SimulatorScreenshot {
        let service = SimulatorService(simctl: FakeSimctl(responses: [capture]), workerFactory: { _ in worker },
                                       attachments: RecordingAttacher(), validator: SimulatorProvider.validateLoose)
        // In-process attach: no read-back, so the queued PNG reaches the screenshot.
        try await service.attach(device)
        return try await service.screenshot(params, keepsFullCapture: keepsFullCapture)
    }

    /// Clockwise picture turns: the capture's top-left marker lands top-right (90), bottom-right (180), bottom-left (270).
    @Test(arguments: [(90, 4, 2, 3, 0), (180, 2, 4, 1, 3), (270, 4, 2, 0, 1)])
    func aPortraitCaptureOfATurnedScreenIsTurned(degrees: Int, width: Int, height: Int, markerX: Int, markerY: Int) async throws {
        let result = try await shot(await foldable(degrees: degrees), capture: Self.marked(2, 4))
        let image = try #require(Self.decode(result.png))
        #expect(image.width == width && image.height == height)
        #expect(Self.isMarker(image, markerX, markerY), "marker not at (\(markerX), \(markerY))")
    }

    /// The agent tool's capture (no kept original) is turned too.
    @Test func theToolCaptureIsTurned() async throws {
        let result = try await shot(await foldable(degrees: 270), capture: Self.marked(2, 4), keepsFullCapture: false)
        let image = try #require(Self.decode(result.png))
        #expect(image.width == 4 && image.height == 2)
        #expect(Self.isMarker(image, 0, 1))
    }

    /// A phone turned with `simulator.rotate` (no fold record): the recorded device rotation turns the capture.
    @Test func aTurnedPhoneTurnsAPortraitCapture() async throws {
        let worker = StubWorker(capabilities: ["hid", "rotation"])
        await worker.setReply("rotate", result: ["degrees": "90", "orientation": "landscapeRight"])
        let service = SimulatorService(simctl: FakeSimctl(responses: [Self.marked(2, 4)]), workerFactory: { _ in worker },
                                       attachments: RecordingAttacher(), validator: SimulatorProvider.validateLoose)
        try await service.attach(device)
        _ = try await service.rotate(device, connection: nil)
        let image = try #require(Self.decode(try await service.screenshot(params).png))
        #expect(image.width == 4 && image.height == 2)
        #expect(Self.isMarker(image, 3, 0))
    }

    /// Unturned screens, and landscape captures of turned ones (the app turned with the screen: the open Duo's inner
    /// screen), come back byte for byte.
    @Test(arguments: [(0, 2, 4), (90, 4, 2), (270, 4, 2), (0, 4, 2)])
    func capturesThatAlreadyShowTheTurnAreUntouched(degrees: Int, width: Int, height: Int) async throws {
        let capture = Self.marked(width, height)
        let result = try await shot(await foldable(degrees: degrees, screen: "inner"), capture: capture)
        #expect(result.png == capture)
    }

    /// A device not attached (screenshot needs no hold) has no known turn: untouched.
    @Test func anUnattachedDeviceIsUntouched() async throws {
        let capture = Self.marked(2, 4)
        let service = SimulatorService(simctl: FakeSimctl(responses: [capture]), workerFactory: { _ in StubWorker() },
                                       attachments: RecordingAttacher(), validator: SimulatorProvider.validateLoose)
        #expect(try await service.screenshot(params).png == capture)
    }

    /// A capture that isn't a decodable image is returned as simctl wrote it, never refused.
    @Test func anUndecodableCaptureIsReturnedAsIs() async throws {
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x01])
        let result = try await shot(await foldable(degrees: 90), capture: png)
        #expect(result.png == png)
    }

    // MARK: images

    /// A `width` x `height` PNG, black with one red pixel at the top left.
    static func marked(_ width: Int, _ height: Int) -> Data {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        // CoreGraphics' origin is bottom left: the top-left pixel is row height - 1.
        context.fill(CGRect(x: 0, y: height - 1, width: 1, height: 1))
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        _ = CGImageDestinationFinalize(destination)
        return data as Data
    }

    static func decode(_ png: Data) -> CGImage? {
        CGImageSourceCreateWithData(png as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
    }

    /// Whether pixel (x, y), origin top left, is the red marker.
    static func isMarker(_ image: CGImage, _ x: Int, _ y: Int) -> Bool {
        let width = image.width, height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return false }
        // A bitmap context's memory runs top row first.
        let offset = (y * width + x) * 4
        return pixels[offset] > 200 && pixels[offset + 1] < 50 && pixels[offset + 2] < 50
    }
}
