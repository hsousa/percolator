import Foundation
import PercolatorProtocol

extension SimulatorService {
    private static let pngSignature = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

    /// `simctl io <udid> screenshot --type=png --display=<display> <file>`: Xcode 27's simctl ignores the documented `-`
    /// (stdout) target and writes a file named `-` into its cwd, so the PNG goes to a file in a private 0700 temp dir that
    /// is read back and removed. A display is always named: foldables (iPhone Duo) have two and simctl refuses to pick one
    /// ("Cannot choose between 2 displays"). `primary` (the main screen; a foldable's cover, 1398x2034), or `primary-1`
    /// (the inner 2007x2853) while the attached foldable's worker last reported the inner screen lit.
    /// `keepsFullCapture: false` (agent tool calls) never adopts the original into the user's cache: `full` stays nil.
    func screenshot(_ params: SimulatorScreenshotParams, keepsFullCapture: Bool = true) async throws -> SimulatorScreenshot {
        try validator(params.udid)
        let display = folds[params.udid]?.screenshotDisplay ?? "primary"
        let directory = try await Self.makePrivateDirectory()
        do {
            let shot = try await screenshot(params, display: display, into: directory, keepsFullCapture: keepsFullCapture)
            await Self.removeDirectory(directory)
            return shot
        } catch {
            await Self.removeDirectory(directory)
            throw error
        }
    }

    /// `slots.simulatorScreenshot` (#1308, ADR 0044): a small still of any booted device for the build queue's detail,
    /// owned or outside, and the app in front. No attach and no hold (the device's reason never turns `live`), nothing
    /// kept or attached.
    func queueScreenshot(udid: String) async throws -> SlotSimulatorScreenshot {
        try validator(udid)
        let display = folds[udid]?.screenshotDisplay ?? "primary"
        let degrees = orientation(udid: udid)
        let directory = try await Self.makePrivateDirectory()
        let jpeg: Data
        do {
            let file = directory.appending(path: "screenshot.png")
            let png = try await capture(udid: udid, display: display, to: file)
            let shown = await Self.turnedAsShown(png, degrees: degrees, file: file)
            let small = try await BlockingIO.run {
                ImageResizer.jpeg(.data(shown), longEdge: SlotSimulatorScreenshot.maxLongEdge, maxBytes: SlotSimulatorScreenshot.maxBytes)
            }
            guard let small else { throw ProtocolError(code: .simulatorUnavailable, message: "Couldn't read the screenshot") }
            jpeg = small.data
            await Self.removeDirectory(directory)
        } catch {
            await Self.removeDirectory(directory)
            throw error
        }
        // Unknown is fine: the picture goes without it.
        let listing = try? await simctl.run(["spawn", udid, "launchctl", "list"])
        try Task.checkCancellation()
        return SlotSimulatorScreenshot(
            jpeg: jpeg, foregroundBundleID: listing.flatMap { SimulatorForegroundApp.bundleID(inLaunchctlList: $0) })
    }

    /// `simctl io <udid> screenshot` into `file`, read back as a PNG.
    private func capture(udid: String, display: String, to file: URL) async throws -> Data {
        let arguments = ["io", udid, "screenshot", "--type=png", "--display=\(display)", file.path]
        do { _ = try await simctl.run(arguments) } catch is CancellationError {
            throw CancellationError()
        } catch SimctlError.outputTooLarge {
            throw ProtocolError(code: .simulatorUnavailable, message: "simctl output was too large")
        } catch {
            throw ProtocolError(code: .simulatorUnavailable, message: "Couldn't capture the simulator screen")
        }
        let png = try await Self.readCapture(file)
        guard png.starts(with: Self.pngSignature) else {
            throw ProtocolError(code: .simulatorUnavailable, message: "The simulator didn't return a PNG image")
        }
        return png
    }

    /// The capture in `directory` (removed by the caller, on `BlockingIO`, whatever happens).
    private func screenshot(
        _ params: SimulatorScreenshotParams, display: String, into directory: URL, keepsFullCapture: Bool
    ) async throws -> SimulatorScreenshot {
        let target = directory.appending(path: "screenshot.png")
        var png = try await capture(udid: params.udid, display: display, to: target)
        png = await Self.turnedAsShown(png, degrees: orientation(udid: params.udid), file: target)
        var info: AttachmentInfo?
        var source: AttachmentInfo?
        if let agent = params.attachTo {
            let name = "Simulator \(Self.stamp(Date())).png"
            info = try await attachments.ingest(data: png, name: name, mimeType: "image/png", agent: agent)
            if let size = params.imageSize {
                // #271: the full capture stays committed as the source a later `attachment.derive` resizes from.
                source = info
                if let resized = await ImageResizer.resized(.data(png), to: size) {
                    // The full capture is attached already: a failed resized copy leaves it the attachment.
                    if let copy = try? await attachments.ingest(data: resized.data, name: name, mimeType: resized.mimeType, agent: agent) {
                        info = copy
                    }
                }
            }
        }
        let inline = try await Self.inlineCopy(of: png)
        var full: SimulatorFullCapture?
        if keepsFullCapture, inline.count != png.count {
            // Downscaled: keep the original for a full-resolution fetch; a failed adopt just means no `full`.
            full = try? await screenshotCache.adopt(target, size: png.count, session: params.sessionID, udid: params.udid)
        }
        return SimulatorScreenshot(png: inline, attachmentID: info?.id, attachment: info, full: full, attachmentSource: source)
    }

    /// `simulator.screenshot.read`: a chunk of a kept full-resolution capture of this session's device.
    func screenshotRead(_ params: SimulatorScreenshotReadParams) async throws -> SimulatorScreenshotChunk {
        try validator(params.udid)
        return try await screenshotCache.read(id: params.id, session: params.sessionID, udid: params.udid,
                                              offset: params.offset, length: params.length)
    }

    /// Largest capture file read back (simctl's stdout cap was 16 MiB; a foldable's inner display PNG is well under this).
    static let maxCaptureBytes = SimulatorFullCapture.maxSize

    /// A fresh `percolator-sim-shot-<uuid>` directory in the temp dir, mode 0700 (created with it: never world-readable).
    /// File work here runs on `BlockingIO`.
    private static func makePrivateDirectory() async throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appending(path: "percolator-sim-shot-\(UUID().uuidString)")
        do {
            try await BlockingIO.run {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                        attributes: [.posixPermissions: 0o700])
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw ProtocolError(code: .simulatorUnavailable, message: "Couldn't capture the simulator screen")
        }
        return directory
    }

    static func removeDirectory(_ directory: URL) async {
        await BlockingIO.runToCompletion { try? FileManager.default.removeItem(at: directory) }
    }

    /// `png` turned to the picture clients show (`SimulatorScreenshotTurn`, #1255), also written over `file` (the full
    /// capture the cache adopts); `png` itself when no turn is needed or it fails.
    private static func turnedAsShown(_ png: Data, degrees: Int, file: URL) async -> Data {
        let turned = try? await BlockingIO.run { () -> Data? in
            guard let size = SimulatorScreenshotTurn.size(png),
                  let turn = SimulatorScreenshotTurn.needed(degrees: degrees, width: size.width, height: size.height),
                  let turned = SimulatorScreenshotTurn.turned(png, degrees: turn),
                  (try? turned.write(to: file)) != nil else { return nil }
            return turned
        }
        return (turned ?? nil) ?? png
    }

    /// The capture file's bytes; empty when simctl left none (refused as not a PNG). Over `maxCaptureBytes` → too large.
    private static func readCapture(_ file: URL) async throws -> Data {
        try await BlockingIO.run {
            guard let handle = try? FileHandle(forReadingFrom: file) else { return Data() }
            defer { try? handle.close() }
            let data = (try? handle.read(upToCount: maxCaptureBytes + 1)) ?? nil
            guard let data else { return Data() }
            guard data.count <= maxCaptureBytes else {
                throw ProtocolError(code: .simulatorUnavailable, message: "simctl output was too large")
            }
            return data
        }
    }

    /// The PNG sent back in the response: `png` itself up to `AttachmentLimits.maxReadBytes`, else a smaller PNG re-encoded
    /// by `ImageNormalizer` (so base64-in-JSON stays under the 16 MiB frame limit). The attachment keeps full resolution.
    private static func inlineCopy(of png: Data) async throws -> Data {
        let cap = Int(AttachmentLimits.maxReadBytes)
        if png.count <= cap { return png }
        return try await BlockingIO.run {
            let file = FileManager.default.temporaryDirectory.appending(path: "sim-shot-\(UUID().uuidString).png")
            defer { try? FileManager.default.removeItem(at: file) }
            guard (try? png.write(to: file)) != nil,
                  let encoded = ImageNormalizer.encode(file, limits: .init(maxEncodedBytes: cap, maxLongEdge: 4096, allowJPEG: false)),
                  encoded.mediaType == "image/png", encoded.data.count <= cap else {
                throw ProtocolError(code: .simulatorUnavailable, message: "The screenshot was too large to return")
            }
            return encoded.data
        }
    }

    /// `yyyy-MM-dd 'at' HH.mm.ss` in the local time zone.
    private static func stamp(_ date: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return String(format: "%04d-%02d-%02d at %02d.%02d.%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0,
                      c.hour ?? 0, c.minute ?? 0, c.second ?? 0)
    }
}
