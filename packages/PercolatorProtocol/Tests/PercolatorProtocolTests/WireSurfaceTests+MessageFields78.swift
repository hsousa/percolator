import Foundation
@testable import PercolatorProtocol

/// Version 78's message field pins (#312): 77's plus `SimulatorScreenshot.full` and the full-capture read types.
extension WireSurfaceTests {
    static let messageFieldSurfaces78: [String: [String]] = messageFieldSurfaces77.merging([
        "SimulatorScreenshot": ["attachment", "attachmentID", "full", "png"],
        "SimulatorFullCapture": ["id", "path", "size"],
        "SimulatorScreenshotReadParams": ["id", "length", "offset", "sessionID", "udid"],
        "SimulatorScreenshotChunk": ["data", "total"],
    ]) { _, added in added }

    /// The keys of 78's new and changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields78() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let full = SimulatorFullCapture(id: "a", size: 1, path: "/x")
        let info = AttachmentInfo(id: AttachmentID(hashing: Data()), name: "a", kind: .file, mimeType: "image/png", size: 0)
        return try [
            "SimulatorScreenshot": keys(SimulatorScreenshot(png: Data([1]), attachmentID: info.id, attachment: info, full: full)),
            "SimulatorFullCapture": keys(full),
            "SimulatorScreenshotReadParams": keys(SimulatorScreenshotReadParams(sessionID: Self.session.id, udid: "U", id: "a", offset: 0, length: 1)),
            "SimulatorScreenshotChunk": keys(SimulatorScreenshotChunk(data: Data([1]), total: 1)),
        ]
    }
}
