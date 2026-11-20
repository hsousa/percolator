import Foundation

/// A conversation's name in its Claude transcript (#835): the `custom-title` line Claude's own `/rename` appends
/// (`{"type":"custom-title","customTitle":…,"sessionId":…}`); the last one wins, and `claude --resume` lists it. Claude
/// keeps its latest near the end (it writes it again after each turn), so only the tail is read. Synchronous file work:
/// callers run it off the cooperative pool.
enum ClaudeTranscriptTitle {
    static let tailBytes = 256 << 10

    private struct Line: Decodable {
        var type: String
        var title: String

        enum CodingKeys: String, CodingKey {
            case type
            case title = "customTitle"
        }
    }

    /// Claude's own key order: `type`, `customTitle`, `sessionId`.
    private static func encoded(_ title: String, sessionID: String) -> Data? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        guard let title = try? encoder.encode(title), let session = try? encoder.encode(sessionID) else { return nil }
        return Data(#"{"type":"custom-title","customTitle":"#.utf8) + title + Data(#","sessionId":"#.utf8) + session + Data("}".utf8)
    }

    /// Appends `title` unless the transcript's latest title already says it. Never creates the file and never follows a
    /// link (it is Claude's file, written only once the conversation ran). True when a line was written.
    @discardableResult
    static func ensure(_ title: String, sessionID: String, transcript url: URL) -> Bool {
        guard latest(in: url) != title else { return false }
        let descriptor = open(url.path, O_WRONLY | O_APPEND | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { return false }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        guard let line = encoded(title, sessionID: sessionID) else { return false }
        // One write (O_APPEND), so a line Claude appends meanwhile never lands inside ours.
        let data = (endsWithNewline(url) ? Data() : Data("\n".utf8)) + line + Data("\n".utf8)
        return (try? handle.write(contentsOf: data)) != nil
    }

    /// The last `custom-title` in the transcript's tail; nil when there is none or the file can't be read.
    static func latest(in url: URL) -> String? {
        guard let tail = tail(of: url, bytes: tailBytes) else { return nil }
        let marker = Data(#""custom-title""#.utf8)
        for line in tail.split(separator: UInt8(ascii: "\n")).reversed() where line.range(of: marker) != nil {
            if let decoded = try? JSONDecoder().decode(Line.self, from: Data(line)), decoded.type == "custom-title" {
                return decoded.title
            }
        }
        return nil
    }

    private static func endsWithNewline(_ url: URL) -> Bool {
        guard let last = tail(of: url, bytes: 1) else { return true }
        return last.isEmpty || last.last == UInt8(ascii: "\n")
    }

    private static func tail(of url: URL, bytes: Int) -> Data? {
        let descriptor = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        guard let size = try? handle.seekToEnd() else { return nil }
        let start = size > UInt64(bytes) ? size - UInt64(bytes) : 0
        guard (try? handle.seek(toOffset: start)) != nil else { return nil }
        return (try? handle.readToEnd()) ?? Data()
    }
}
