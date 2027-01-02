import Foundation
import PercolatorProtocol

/// Where a conversation in an agent's own store ran, and when it was last written (#1728). Nothing said in it: what a
/// provider reads of its store for this ends here.
struct StoredConversation: Hashable, Sendable {
    /// The provider's id, the same in every home a copy is in.
    var id: String
    /// The working directory it started in, as the provider wrote it.
    var folder: String
    var lastUsed: Date
}

/// A directory a provider keeps conversations under: Claude's config directory, Codex's home.
struct ConversationHome: Hashable, Sendable {
    var provider: ProviderID
    var directory: URL
}

/// Reads the start of a JSON-lines file a provider is writing. The file is foreign: a regular file only, no link followed,
/// bounded.
enum StoredConversationFile {
    private static let chunk = 64 << 10

    /// Hands each line to `read` until it answers something but nil, then adds when the file was last written. Nil when it
    /// never does in `maxBytes`, or the file can't be read.
    static func first<Value>(in url: URL, maxBytes: Int, _ read: (Data) -> Value?) -> (value: Value, modified: Date)? {
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        let modified = Date(timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec))
        var line = Data(), total = 0
        while total < maxBytes, let data = try? handle.read(upToCount: chunk), !data.isEmpty {
            total += data.count
            var start = data.startIndex
            while let end = data[start...].firstIndex(of: UInt8(ascii: "\n")) {
                line.append(data[start..<end])
                if let value = read(line) { return (value, modified) }
                line.removeAll(keepingCapacity: true)
                start = data.index(after: end)
            }
            line.append(data[start...])
        }
        // A last line without its newline; one cut short by the limit doesn't parse.
        return line.isEmpty ? nil : read(line).map { ($0, modified) }
    }
}
