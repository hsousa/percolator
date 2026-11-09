import Foundation
@testable import PercolatorProtocol

/// Version 76's message field pins (#318): 75's plus the browser CDP types and tool result images.
extension WireSurfaceTests {
    static let messageFieldSurfaces76: [String: [String]] = messageFieldSurfaces75.merging([
        "BrowserCdpParams": ["method", "params", "tabID"],
        "BrowserCdpResult": ["error", "result"],
        "BrowserCdpError": ["code", "message"],
        "ToolResult": ["content", "images", "isError", "toolUseID", "truncated"],
        "ToolResultImage": ["data", "height", "mimeType", "width"],
    ]) { _, added in added }

    /// The keys of 76's new types, every field set (merged into `currentVersionMatchesItsPinnedMessageFields`).
    static func messageFields76() throws -> [String: [String]] {
        func keys(_ value: some Encodable) throws -> [String] {
            (try JSONSerialization.jsonObject(with: PercolatorJSON.encoder().encode(value)) as? [String: Any])?.keys.sorted() ?? []
        }
        let image = ToolResultImage(mimeType: "image/jpeg", data: Data([1]), width: 1, height: 1)
        return try [
            "BrowserCdpParams": keys(BrowserCdpParams(tabID: Self.browserTab, method: "Runtime.evaluate", params: .object([:]))),
            "BrowserCdpResult": keys(BrowserCdpResult(result: .object([:]), error: BrowserCdpError(code: 1, message: "m"))),
            "BrowserCdpError": keys(BrowserCdpError(code: 1, message: "m")),
            "ToolResult": keys(ToolResult(toolUseID: "t", content: "", isError: false, truncated: false, images: [image])),
            "ToolResultImage": keys(image),
        ]
    }
}
