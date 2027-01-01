import Foundation
import PercolatorProtocol

/// What an extension may say (#1709, ADR 0076): its version once, then the issue each of its tabs shows. Nothing here changes
/// anything, and nothing may be added that does.
enum IssueLinkRequest: Equatable, Sendable {
    /// `browser` is added by the helper, which knows who started it.
    case hello(version: String, browser: String?)
    /// Tab `id` shows `item`; nil: none any more.
    case ask(id: Int, item: WorkItem?)

    static let maxVersion = 100

    private struct Wire: Codable {
        var hello: String?
        var browser: String?
        var id: Int?
        var url: String?
    }

    /// Nil: not a message of ours. An address that is no GitHub issue's asks for nothing.
    init?(_ data: Data) {
        guard let wire = try? JSONDecoder().decode(Wire.self, from: data) else { return nil }
        if let version = wire.hello {
            guard version.utf8.count <= Self.maxVersion, wire.id == nil, wire.url == nil else { return nil }
            self = .hello(version: version, browser: wire.browser)
        } else if let id = wire.id, (1...Int(Int32.max)).contains(id) {
            self = .ask(id: id, item: wire.url.flatMap(Self.issue(at:)))
        } else {
            return nil
        }
    }

    /// The one tracker with a script (`helpers/issue-section`).
    static func issue(at address: String) -> WorkItem? {
        WorkItemRecognizer.item(for: address).flatMap { $0.tracker == .github ? $0 : nil }
    }

    var data: Data {
        let wire = switch self {
        case .hello(let version, let browser): Wire(hello: version, browser: browser)
        case .ask(let id, let item): Wire(id: id, url: item?.url)
        }
        return (try? JSONEncoder().encode(wire)) ?? Data()
    }
}

/// What the extension is told.
struct IssueLinkReply: Codable, Equatable, Sendable {
    /// The app took the connection; false: no longer, its browser was turned off. Never reaches the extension.
    var welcome: Bool?
    var id: Int?
    /// Nil: nothing to draw.
    var state: IssueSection?
    /// What the section's button opens (`AppURLRoute`). The page never sees it.
    var link: String?

    var data: Data { (try? JSONEncoder().encode(self)) ?? Data() }

    static func closed(id: Int, item: WorkItem, scheme: String) -> IssueLinkReply {
        IssueLinkReply(id: id, state: .closed(item), link: AppURLRoute.issueURL(item, scheme: scheme).absoluteString)
    }
}

/// Chromium's native messaging: a length in the Mac's byte order, then that many bytes of JSON.
struct NativeMessageDecoder {
    enum Failure: Error { case tooLong(Int) }

    static let maxLength = 64 * 1024
    private var buffer = Data()

    mutating func append(_ bytes: Data) throws -> [Data] {
        buffer.append(bytes)
        var messages: [Data] = []
        while buffer.count >= 4 {
            let length = buffer.prefix(4).enumerated().reduce(0) { $0 | Int($1.element) << (8 * $1.offset) }
            guard length <= Self.maxLength else { throw Failure.tooLong(length) }
            guard buffer.count >= 4 + length else { break }
            messages.append(Data(buffer.dropFirst(4).prefix(length)))
            buffer = Data(buffer.dropFirst(4 + length))
        }
        return messages
    }

    static func encode(_ message: Data) -> Data {
        withUnsafeBytes(of: UInt32(message.count).littleEndian) { Data($0) } + message
    }
}
