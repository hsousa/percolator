import Foundation
import PercolatorProtocol

/// The numbering shared by a prompt's attachment tokens (`[Image #n]`, `[File #n]`) and the placeholders a Claude
/// transcript line decodes to (the provider's transcript mode): an image's id is the hash of its bytes, its number the
/// token the text before it ends with, else `unnumbered`.
enum AttachmentResolution {
    static let unnumbered = 0
    /// A token ending the text: its word and number (`trailingTokenNumber`, `PromptSegments.namingUnsent`).
    static var trailingToken: Regex<(Substring, Substring, Substring)> { /\[(Image|File) #(\d+)\]$/ }

    /// A placeholder whose id is the hash of the image's bytes (Claude's transcript).
    static func placeholder(_ id: AttachmentID, number: Int?) -> PromptAttachment {
        PromptAttachment(number: number ?? unnumbered, id: id, info: nil)
    }

    static func trailingTokenNumber(_ text: String) -> Int? {
        text.firstMatch(of: trailingToken).flatMap { Int($0.output.2) }
    }
}
