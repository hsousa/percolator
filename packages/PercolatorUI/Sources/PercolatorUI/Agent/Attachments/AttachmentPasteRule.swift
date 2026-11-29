import UniformTypeIdentifiers

/// What a pasteboard item is to the composer, by its type identifiers in the item's preference order (both platforms).
enum AttachmentPasteRule {
    /// Text copied from a rich app often carries a picture of itself too: the image counts only when the item's preferred
    /// (first) type is an image, or the item has no text.
    static func imageIsTheContent(_ types: [String]) -> Bool {
        guard let first = types.first else { return false }
        if UTType(first)?.conforms(to: .image) == true { return true }
        return !types.contains(where: isText)
    }

    /// The type to load the item's attachment as; nil: the field pastes it as text (text, web links, private data).
    static func attachableType(_ types: [String]) -> UTType? {
        let known = types.compactMap { UTType($0) }
        let contents = known.filter { !$0.conforms(to: .url) }
        // A copied file, whatever it holds.
        if types.contains(UTType.fileURL.identifier) { return contents.first { $0.conforms(to: .data) } }
        if let image = contents.first(where: { $0.conforms(to: .image) }) { return imageIsTheContent(types) ? image : nil }
        if types.contains(where: isText) { return nil }
        // Documents, media and archives only: an app's private data stays with the field.
        return contents.first { type in [UTType.content, .archive].contains { type.conforms(to: $0) } }
    }

    private static func isText(_ identifier: String) -> Bool {
        guard let type = UTType(identifier) else { return false }
        return [UTType.text, .rtfd, .flatRTFD].contains { type.conforms(to: $0) }
    }
}
