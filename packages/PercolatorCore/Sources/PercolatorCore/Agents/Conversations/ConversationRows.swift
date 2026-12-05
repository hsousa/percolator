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
        let columns = searchColumns(item)
        row.text = columns.text
        row.toolNames = columns.toolNames
        row.toolInputs = columns.toolInputs
        switch item {
        case .user(let message):
            row.time = message.sentAt
            row.messageID = message.id
        case .assistant(let message):
            row.time = message.sentAt
            row.messageID = message.id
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

    /// What `history.search` finds in an item (#870): a prompt, a reply's text, its tool calls' names and the string
    /// values of their inputs. Nothing of a subagent's items, nor of the other kinds (the index skips them by kind).
    static func searchColumns(_ item: ConversationItem) -> StoredSearchColumns {
        switch item {
        case .user(let message) where message.parentToolUseID == nil:
            return StoredSearchColumns(text: message.text.isEmpty ? nil : message.text)
        case .assistant(let message) where message.parentToolUseID == nil:
            let texts = message.blocks.compactMap { if case .text(let text) = $0 { text } else { nil } }
            let uses = message.blocks.compactMap { if case .toolUse(let use) = $0 { use } else { nil } }
            let inputs = uses.flatMap { strings(in: $0.input) }.filter { $0.unicodeScalars.count <= maxIndexedInputLength }
            return StoredSearchColumns(
                text: texts.isEmpty ? nil : texts.joined(separator: "\n"),
                toolNames: uses.isEmpty ? nil : uses.map(\.name).joined(separator: " "),
                toolInputs: inputs.isEmpty ? nil : inputs.joined(separator: "\n")
            )
        case .user, .assistant, .turnResult, .processExit, .notice, .unrecognized:
            return StoredSearchColumns()
        }
    }

    /// The string values of a tool input, object keys in order (a snippet of raw JSON is unreadable).
    private static func strings(in value: JSONValue) -> [String] {
        switch value {
        case .string(let string): string.isEmpty ? [] : [string]
        case .array(let values): values.flatMap(strings(in:))
        case .object(let fields): fields.sorted { $0.key < $1.key }.flatMap { strings(in: $0.value) }
        default: []
        }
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

    /// Longest tool-input value `history.search` indexes (#1278, in Unicode scalars, as SQLite's `length` counts): paths,
    /// commands and patterns, never file bodies. Migration `6-compact-conversations` applies the same cut in SQL.
    static let maxIndexedInputLength = 200

    /// What an aged-out result shows in place of its output (`ConversationLog.toolOutputRetention`).
    static let agedOutText = "Output no longer kept (older than \(Int(ConversationLog.toolOutputRetention / 86_400)) days)."

    /// The result payload with its output dropped: text replaced by `agedOutText`, pictures gone; the tool-use id,
    /// `isError` and the person's question answers kept. Nil for a payload that doesn't decode (left as it is).
    static func agedOut(_ payload: Data) -> Data? {
        guard var stored = try? PercolatorJSON.decoder().decode(ResultPayload.self, from: payload) else { return nil }
        stored.result.content = agedOutText
        stored.result.truncated = false
        stored.result.omittedBytes = nil
        stored.result.images = nil
        stored.images = nil
        return try? encoder().encode(stored)
    }

    static func row(_ result: ToolResult, at time: Date) throws -> StoredToolResult {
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
        return StoredToolResult(toolUseID: result.toolUseID, isError: result.isError, time: time, payload: payload, blobs: blobs)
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
