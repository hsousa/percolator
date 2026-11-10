import Foundation
@testable import PercolatorProtocol

/// Version 82's message field pins (#271): 81's plus `attachment.derive`, a screenshot's `imageSize`/`attachmentSource`.
extension WireSurfaceTests {
    static let messageFieldSurfaces82: [String: [String]] = messageFieldSurfaces81.merging([
        "AttachmentDeriveParams": ["agentID", "id", "imageSize"],
        "SimulatorScreenshotParams": ["attachTo", "imageSize", "sessionID", "udid"],
        "SimulatorScreenshot": ["attachment", "attachmentID", "attachmentSource", "full", "png"],
    ]) { _, added in added }

    /// The keys of 82's new and changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields82() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let info = AttachmentInfo(id: AttachmentID(hashing: Data()), name: "a", kind: .image, mimeType: "image/png", size: 0)
        let agent = AgentID(host: HostID(rawValue: "h"), local: "a")
        let shot = SimulatorScreenshot(png: Data([1]), attachmentID: info.id, attachment: info,
                                       full: SimulatorFullCapture(id: "a", size: 1, path: "/x"), attachmentSource: info)
        return try [
            "AttachmentDeriveParams": keys(AttachmentDeriveParams(agentID: agent, id: info.id, imageSize: .small)),
            "SimulatorScreenshotParams": keys(SimulatorScreenshotParams(sessionID: Self.session.id, udid: "U", attachTo: agent, imageSize: .large)),
            "SimulatorScreenshot": keys(shot),
        ]
    }
}
