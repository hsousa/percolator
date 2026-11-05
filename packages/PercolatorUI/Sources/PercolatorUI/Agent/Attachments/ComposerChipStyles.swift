#if os(macOS)
import CoreGraphics
import PercolatorClient

/// The composer field's chip look per token number in the text (#270): a token with an item takes its state (failed or
/// missing warn, else normal; an image's local thumbnail when decoded); a token with no item (typed or pasted stray
/// number, or no attachments input) is no attached file and is sent as text, so it looks detached.
enum ComposerChipStyles {
    static func styles(attachments: ComposerAttachments, text: String, thumbnails: [Int: CGImage]) -> [Int: ComposerChipStyle] {
        var styles: [Int: ComposerChipStyle] = [:]
        for number in Set(ComposerAttachments.numbers(in: text)) {
            guard let item = attachments.item(number) else {
                styles[number] = .detached
                continue
            }
            let state: ComposerChipStyle.State = switch item.state {
            case .missing: .missing
            case .failed: .failed
            case .uploading, .ready: .normal
            }
            styles[number] = ComposerChipStyle(state, thumbnail: item.kind == .image ? thumbnails[number] : nil)
        }
        return styles
    }
}
#endif
