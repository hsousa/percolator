import CryptoKit
import Foundation
import PercolatorProtocol
internal import PercolatorStore

/// Conversation items and tool results as store rows and back (ADR 0028). The payload (the wire JSON, thumbnails taken
/// out to blobs) is the only truth; the derived columns are rebuilt from it and never read back here.
enum ConversationRows {
    /// A stored tool result's payload: the result without picture bytes, and its pictures by hash, in order.
    struct ResultPayload: Codable, Hashable, Sendable {
        var result: ToolResult
        var images: [ImageRef]?
    }

    struct ImageRef: Codable, Hashable, Sendable {
        var sha256: String
        var mimeType: String
        var width: Int
        var height: Int
    }

    static func encoder() -> JSONEncoder {
        let encoder = PercolatorJSON.encoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }

    static func row(_ item: ConversationItem, at position: Int) throws -> StoredItem {
        let payload = try encoder().encode(item)
        var row = StoredItem(position: position, kind: kind(of: item), payload: payload)
        switch item {
        case .user(let message):
            row.time = message.sentAt
            row.messageID = message.id
            row.text = message.text
        case .assistant(let message):
            row.time = message.sentAt
            row.messageID = message.id
            let texts = message.blocks.compactMap { if case .text(let text) = $0 { text } else { nil } }
            row.text = texts.isEmpty ? nil : texts.joined(separator: "\n")
            let uses = message.blocks.compactMap { if case .toolUse(let use) = $0 { use } else { nil } }
            if !uses.isEmpty {
                row.toolNames = uses.map(\.name).joined(separator: " ")
                row.toolInputs = uses.compactMap { try? String(decoding: encoder().encode($0.input), as: UTF8.self) }.joined(separator: "\n")
            }
        case .turnResult(let result):
            row.text = result.text
        case .processExit(let exit):
            row.text = exit.message
        case .notice(let notice):
            row.time = notice.sentAt
            row.text = notice.text
        case .unrecognized:
            break
        }
        return row
    }

    static func kind(of item: ConversationItem) -> String {
        switch item {
        case .user: "user"
        case .assistant: "assistant"
        case .turnResult: "turnResult"
        case .processExit: "processExit"
        case .notice: "notice"
        case .unrecognized: "unrecognized"
        }
    }

    static func row(_ result: ToolResult) throws -> StoredToolResult {
        var bare = result
        bare.images = nil
        var refs: [ImageRef] = []
        var blobs: [StoredBlob] = []
        for image in result.images ?? [] {
            let hash = SHA256.hash(data: image.data).map { String(format: "%02x", $0) }.joined()
            refs.append(ImageRef(sha256: hash, mimeType: image.mimeType, width: image.width, height: image.height))
            blobs.append(StoredBlob(sha256: hash, mime: image.mimeType, data: image.data))
        }
        let payload = try encoder().encode(ResultPayload(result: bare, images: refs.isEmpty ? nil : refs))
        return StoredToolResult(toolUseID: result.toolUseID, isError: result.isError, text: result.content, payload: payload, blobs: blobs)
    }

    /// The conversation's `items` and `toolResults` rebuilt from rows. An item that doesn't decode comes back as
    /// `.unrecognized` (its type decides, never the row); a result that doesn't decode is left out; a picture whose
    /// blob is gone is dropped from its result.
    static func conversation(items: [StoredItem], results: [StoredToolResult], blob: (String) -> StoredBlob?) -> Conversation {
        let decoder = PercolatorJSON.decoder()
        var conversation = Conversation()
        conversation.items = items.sorted { $0.position < $1.position }.map { row in
            (try? decoder.decode(ConversationItem.self, from: row.payload)) ?? .unrecognized(.null)
        }
        conversation.baseIndex = items.map(\.position).min() ?? 0
        for row in results {
            guard let payload = try? decoder.decode(ResultPayload.self, from: row.payload) else { continue }
            var result = payload.result
            let images = (payload.images ?? []).compactMap { ref -> ToolResultImage? in
                blob(ref.sha256).map { ToolResultImage(mimeType: ref.mimeType, data: $0.data, width: ref.width, height: ref.height) }
            }
            result.images = images.isEmpty ? nil : images
            conversation.toolResults[result.toolUseID] = result
        }
        return conversation
    }
}
