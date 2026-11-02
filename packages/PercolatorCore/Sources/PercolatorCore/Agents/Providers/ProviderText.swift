import Foundation
import PercolatorProtocol

/// Text helpers shared by every provider adapter.
enum ProviderText {
    /// `text` cut to `ToolResult.maxContentLength` characters, saying how much was cut.
    static func capped(_ text: String) -> String {
        let limit = ToolResult.maxContentLength
        guard text.count > limit else { return text }
        return String(text.prefix(limit)) + "\n… [truncated \(text.count - limit) characters]"
    }
}
