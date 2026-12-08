import CoreGraphics
import Foundation
import ImageIO
import PercolatorProtocol
import Testing
import UniformTypeIdentifiers
@testable import PercolatorCore

/// `slots.simulatorScreenshot` (#1308): `SimulatorService.queueScreenshot` and the foreground app it reads.
@Suite(.timeLimit(.minutes(1))) struct SimulatorQueueScreenshotTests {
    private static let udid = "11111111-2222-3333-4444-555555555555"

    private func make(_ simctl: FakeSimctl, strict: Bool = false) -> SimulatorService {
        SimulatorService(
            simctl: simctl, workerFactory: { _ in StubWorker() }, attachments: RecordingAttacher(),
            validator: strict ? SimulatorProvider.validateUUID : SimulatorProvider.validateLoose)
    }

    /// A PNG of noise, so quality and size both matter.
    private static func png(width: Int, height: Int) throws -> Data {
        var random = SystemRandomNumberGenerator()
        let pixels = Data((0..<(width * height * 4)).map { _ in UInt8.random(in: 0...255, using: &random) })
        let provider = try #require(CGDataProvider(data: pixels as CFData))
        let image = try #require(CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return data as Data
    }

    private static func listing(_ apps: [String]) -> Data {
        let lines = apps.enumerated().map { "\(100 + $0.offset)\t0\tUIKitApplication:\($0.element)[ab12][rb-legacy]" }
        return Data((["PID\tStatus\tLabel", "40086\t0\tcom.apple.SpringBoard"] + lines).joined(separator: "\n").utf8)
    }

    @Test func aStillIsASmallJPEGWithTheForegroundAppAndNoHold() async throws {
        let simctl = FakeSimctl(responses: [try Self.png(width: 900, height: 1800), Self.listing(["com.example.game"])])
        let service = make(simctl)
        let shot = try await service.queueScreenshot(udid: Self.udid)
        #expect(shot.jpeg.count <= SlotSimulatorScreenshot.maxBytes)
        let probe = try #require(ImageResizer.probe(.data(shot.jpeg)))
        #expect(max(probe.width, probe.height) <= SlotSimulatorScreenshot.maxLongEdge)
        #expect(shot.jpeg.starts(with: [0xFF, 0xD8]))
        #expect(shot.foregroundBundleID == "com.example.game")
        #expect(await !service.isInUse(udid: Self.udid))
        #expect(await service.holdKinds().isEmpty)
        let target = try #require(simctl.screenshotTargets.first)
        #expect(simctl.calls == [
            ["io", Self.udid, "screenshot", "--type=png", "--display=primary", target.path],
            ["spawn", Self.udid, "launchctl", "list"],
        ])
        #expect(!FileManager.default.fileExists(atPath: (target.path as NSString).deletingLastPathComponent))
    }

    @Test func aSmallScreenIsNotEnlarged() async throws {
        let simctl = FakeSimctl(responses: [try Self.png(width: 20, height: 40), Data()])
        let shot = try await make(simctl).queueScreenshot(udid: Self.udid)
        let probe = try #require(ImageResizer.probe(.data(shot.jpeg)))
        #expect(probe.width == 20 && probe.height == 40)
        #expect(shot.foregroundBundleID == nil)
    }

    @Test func aFailedForegroundListingKeepsThePicture() async throws {
        let simctl = FakeSimctl(script: [.success(try Self.png(width: 20, height: 40)), .failure(SimctlError.timedOut)])
        let shot = try await make(simctl).queueScreenshot(udid: Self.udid)
        #expect(shot.foregroundBundleID == nil)
        #expect(!shot.jpeg.isEmpty)
    }

    @Test func aDeviceSimctlRefusesIsUnavailableAndLeavesNothing() async throws {
        let simctl = FakeSimctl(failures: [SimctlError.failed(status: 164, message: "Invalid device")])
        await #expect(performing: { _ = try await make(simctl).queueScreenshot(udid: Self.udid) }, throws: {
            ($0 as? ProtocolError)?.code == .simulatorUnavailable
        })
        let target = try #require(simctl.calls.first?.last)
        #expect(!FileManager.default.fileExists(atPath: (target as NSString).deletingLastPathComponent))
        #expect(simctl.calls.count == 1)
    }

    @Test func anInvalidUDIDNeverReachesSimctl() async {
        let simctl = FakeSimctl(responses: [])
        await #expect(performing: { _ = try await make(simctl, strict: true).queueScreenshot(udid: "--help") }, throws: {
            ($0 as? ProtocolError)?.code == .invalidRequest
        })
        #expect(simctl.calls.isEmpty)
    }

    @Test(arguments: [
        ([], nil),
        (["com.apple.Spotlight", "com.apple.chrono.WidgetRenderer-Default"], nil),
        (["com.apple.Spotlight", "com.example.game"], "com.example.game"),
        (["com.example.game", "com.example.other"], nil),
        (["com.example.game", "com.example.game"], "com.example.game"),
    ] as [([String], String?)])
    func theForegroundAppIsTheOneRunningAppThatIsNotApples(_ apps: [String], _ expected: String?) {
        #expect(SimulatorForegroundApp.bundleID(inLaunchctlList: Self.listing(apps)) == expected)
    }

    @Test func anAppThatIsNotRunningDoesNotCount() {
        let data = Data("PID\tStatus\tLabel\n-\t0\tUIKitApplication:com.example.game[ab12][rb-legacy]\ngarbage".utf8)
        #expect(SimulatorForegroundApp.bundleID(inLaunchctlList: data) == nil)
    }
}
