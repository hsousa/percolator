import Foundation

/// How conversation payloads (`item.payload`, `toolResult.payload`) sit on disk (#1278): raw DEFLATE (RFC 1951,
/// `NSData.CompressionAlgorithm.zlib`), every row, since migration 6. Callers of `ConversationStore` only see the plain
/// bytes.
enum PayloadCoding {
    static func deflate(_ data: Data) throws -> Data {
        guard !data.isEmpty else { return data }
        return try (data as NSData).compressed(using: .zlib) as Data
    }

    /// The plain bytes; empty for bytes that don't inflate (the caller skips the row as undecodable, leaving it in place).
    static func inflate(_ data: Data) -> Data {
        guard !data.isEmpty else { return data }
        return ((try? (data as NSData).decompressed(using: .zlib)) as Data?) ?? Data()
    }
}
