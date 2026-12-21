import Foundation
import PercolatorProtocol

/// The images a turn generated (#1522), one row under its reply and outside its fold: one picture alone, or the selected
/// one large beside (or over) a strip of the others. Added by `TurnFolding`. A pick is a row-state key per image
/// (`pickKey`), so it survives cell reuse and the turn's end.
public struct TurnGallery: Hashable, Identifiable, Sendable {
    /// One generated picture; nil `picture`: still generating.
    public struct Image: Hashable, Identifiable, Sendable {
        public let toolUseID: String
        /// Its place in the call's result.
        public let index: Int
        public let picture: ToolResultImage?
        /// The saved original.
        public let path: String?

        /// The same while it generates and once it is there: a pick stays.
        public var id: String { "\(toolUseID)-\(index)" }

        /// What the viewer shows (`ToolFile.viewerSource`); nil while it generates.
        var source: ImageViewerItem.Source? {
            picture.map { picture in
                path.map { .saved(path: $0, thumbnail: picture.data) } ?? .picture(picture.data, path: nil)
            }
        }
    }

    static let idPrefix = "turn-gallery-"
    static let pickSeparator = "#pick-"

    /// The prompt the turn answers.
    public let promptID: String
    /// In the order they were asked for; never empty.
    public let images: [Image]
    /// The image the person picked; nil: the newest.
    public let pickedID: String?

    public var id: String { Self.id(promptID: promptID) }

    static func id(promptID: String) -> String { idPrefix + promptID }

    /// The row-state key that is on while `imageID` is picked (`TranscriptRowState.toggle` turns the others off).
    static func pickKey(promptID: String, imageID: String) -> String { id(promptID: promptID) + pickSeparator + imageID }

    /// The gallery row a pick key belongs to; nil for another key.
    static func row(ofPickKey key: String) -> String? {
        guard key.hasPrefix(idPrefix), let separator = key.range(of: pickSeparator) else { return nil }
        return String(key[..<separator.lowerBound])
    }

    /// The image shown large: the picked one, else the newest finished, else the newest.
    var selectedIndex: Int {
        images.firstIndex { $0.id == pickedID } ?? images.lastIndex { $0.picture != nil } ?? images.count - 1
    }

    /// The gallery of a turn's `calls` (its top-level ones: a subagent's images stay in its card); nil without an image.
    /// An image `reply` draws itself is left out.
    static func make(promptID: String, calls: [ToolRow], reply: String?, isPicked: (String) -> Bool) -> TurnGallery? {
        var images = calls.filter(ToolLayout.makesPicture).flatMap { call in
            let path = ToolFile.path(of: call)
            guard let pictures = call.result?.images else {
                return [Image(toolUseID: call.id, index: 0, picture: nil, path: path)]
            }
            return pictures.enumerated().map { Image(toolUseID: call.id, index: $0.offset, picture: $0.element, path: path) }
        }
        guard !images.isEmpty else { return nil }
        if let reply {
            let embedded = TranscriptFileLinks.files(Set(images.compactMap(\.path)), namedBy: TranscriptFileLinks.imagePaths(in: reply))
            images.removeAll { $0.path.map(embedded.contains) ?? false }
        }
        guard !images.isEmpty else { return nil }
        let picked = images.first { isPicked(pickKey(promptID: promptID, imageID: $0.id)) }
        return TurnGallery(promptID: promptID, images: images, pickedID: picked?.id)
    }
}
