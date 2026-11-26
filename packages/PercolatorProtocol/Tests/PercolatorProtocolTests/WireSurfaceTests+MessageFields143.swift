import Foundation
@testable import PercolatorProtocol

/// Version 143's message field pins (#868): 141's plus `ToolResult.omittedBytes` and `DiskUsage`'s database sizes.
extension WireSurfaceTests {
    static let messageFieldSurfaces143: [String: [String]] = messageFieldSurfaces141.merging([
        "ToolResult": ["content", "images", "isError", "omittedBytes", "questionAnswers", "toolUseID", "truncated"],
        "DiskUsage": ["checkouts", "databaseBackupBytes", "databaseBytes", "projectID", "scannedAt", "volumes"],
    ]) { _, added in added }

    /// The keys of 143's changed types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields143() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let image = ToolResultImage(mimeType: "image/jpeg", data: Data([1]), width: 1, height: 1)
        let answer = QuestionAnswer(question: "q", answer: "a")
        let result = ToolResult(
            toolUseID: "t", content: "", isError: false, truncated: true, images: [image], questionAnswers: [answer], omittedBytes: 9
        )
        let usage = DiskUsage(
            projectID: ProjectID(host: HostID(rawValue: "h"), local: "p"), scannedAt: Date(timeIntervalSince1970: 0), volumes: [], checkouts: [],
            databaseBytes: 1, databaseBackupBytes: 2
        )
        return ["ToolResult": try keys(result), "DiskUsage": try keys(usage)]
    }
}
