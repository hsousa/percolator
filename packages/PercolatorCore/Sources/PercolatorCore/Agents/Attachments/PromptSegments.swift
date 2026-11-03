import Foundation
import PercolatorProtocol

/// One piece of a prompt as a provider sends it: text, or an image to attach natively. Files are already text here.
enum PromptPart: Hashable, Sendable {
    case text(String)
    case image(ResolvedAttachment)
}

/// Where a prompt's attachments go (provider-neutral; `Agents/Attachments/AGENTS.md`).
enum PromptSegments {
    enum Segment: Hashable, Sendable {
        case text(String)
        /// `token` is the text that placed it; nil for an attachment appended because no token named it.
        case attachment(ResolvedAttachment, token: String?)
    }

    static var token: Regex<(Substring, Substring)> { /\[(?:Image|File) #(\d+)\]/ }

    static func split(_ text: String, attachments: [ResolvedAttachment]) -> [Segment] {
        guard !attachments.isEmpty else { return text.isEmpty ? [] : [.text(text)] }
        let byNumber = Dictionary(attachments.map { ($0.number, $0) }, uniquingKeysWith: { first, _ in first })
        var segments: [Segment] = []
        var used = Set<Int>()
        var cursor = text.startIndex
        for match in text.matches(of: token) {
            guard let number = Int(match.output.1), let attachment = byNumber[number] else { continue }
            if cursor < match.range.lowerBound { segments.append(.text(String(text[cursor..<match.range.lowerBound]))) }
            segments.append(.attachment(attachment, token: String(text[match.range])))
            used.insert(number)
            cursor = match.range.upperBound
        }
        if cursor < text.endIndex { segments.append(.text(String(text[cursor...]))) }
        let unplaced = attachments.filter { !used.contains($0.number) }.sorted { $0.number < $1.number }
        if !unplaced.isEmpty, !text.isEmpty { segments.append(.text("\n")) }
        segments += unplaced.map { .attachment($0, token: nil) }
        return segments
    }

    static func parts(_ text: String, attachments: [ResolvedAttachment]) -> [PromptPart] {
        var parts: [PromptPart] = []
        func appendText(_ string: String) {
            guard !string.isEmpty else { return }
            if case .text(let previous)? = parts.last { parts[parts.count - 1] = .text(previous + string) } else { parts.append(.text(string)) }
        }
        for segment in split(text, attachments: attachments) {
            switch segment {
            case .text(let string):
                appendText(string)
            case .attachment(let attachment, let token):
                switch attachment.info.kind {
                case .image:
                    appendText(token ?? "[Image #\(attachment.number)]")
                    parts.append(.image(attachment))
                case .file:
                    appendText(fileText(attachment))
                }
            }
        }
        return parts
    }

    /// The text the published `UserMessage` shows, equal to what a rebuilt transcript shows for the same prompt: typed tokens
    /// kept (an image's own token text), files always `[File #n]`, unreferenced attachments appended as tokens.
    static func displayText(_ text: String, attachments: [ResolvedAttachment]) -> String {
        split(text, attachments: attachments).map { segment in
            switch segment {
            case .text(let string): string
            case .attachment(let attachment, let token):
                attachment.info.kind == .image ? token ?? "[Image #\(attachment.number)]" : "[File #\(attachment.number)]"
            }
        }.joined()
    }

    /// What the published `UserMessage` carries: each placed attachment with its token number and info, in order of first
    /// placement (appended ones last), one per number.
    static func placed(_ text: String, attachments: [ResolvedAttachment]) -> [PromptAttachment] {
        var seen = Set<Int>()
        return split(text, attachments: attachments).compactMap { segment in
            guard case .attachment(let attachment, _) = segment, seen.insert(attachment.number).inserted else { return nil }
            return PromptAttachment(number: attachment.number, id: attachment.info.id, info: attachment.info)
        }
    }

    static func fileText(_ attachment: ResolvedAttachment) -> String {
        "[File #\(attachment.number): \(attachment.path.path)]"
    }

    /// `parts` with every image `sends` refuses (one its provider couldn't prepare) made text: the token that placed it (the
    /// end of the text before it) becomes `[<typed word> #n: <abs path>]` (`Image` when appended), as a file's does, so the
    /// agent can still open it and a rebuild maps it back to the typed token (`AttachmentResolution`). Adjacent text merged.
    static func namingUnsent(_ parts: [PromptPart], sends: (ResolvedAttachment) -> Bool) -> [PromptPart] {
        var result: [PromptPart] = []
        func appendText(_ string: String) {
            guard !string.isEmpty else { return }
            if case .text(let previous)? = result.last { result[result.count - 1] = .text(previous + string) } else { result.append(.text(string)) }
        }
        for part in parts {
            switch part {
            case .text(let string):
                appendText(string)
            case .image(let attachment) where sends(attachment):
                result.append(part)
            case .image(let attachment):
                // The typed word is kept (`[File #n]` typed for an image stays File), so live and rebuilt text agree.
                var word = "Image"
                if case .text(let previous)? = result.last, let match = previous.firstMatch(of: AttachmentResolution.trailingToken),
                   Int(match.output.2) == attachment.number {
                    word = String(match.output.1)
                    let kept = String(previous[..<match.range.lowerBound])
                    if kept.isEmpty { result.removeLast() } else { result[result.count - 1] = .text(kept) }
                }
                appendText("[\(word) #\(attachment.number): \(attachment.path.path)]")
            }
        }
        return result
    }
}
