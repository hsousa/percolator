#if os(macOS)
import Foundation
import PercolatorProtocol
import Security

/// The Safari extension's native half (#1710, ADR 0077), which has no lasting connection to its scripts as a Chromium helper has:
/// each request names every tab's issue and what the scripts know about it, and is answered once the app says something else, or
/// after `patience` with nothing. Lets nothing else through (`IssueLinkRelay`).
public actor SafariIssueLink {
    /// `IssueLinkRequest.hello`'s browser.
    public static let browser = "safari"
    /// How long a request waits for news. Safari ends an extension that keeps one for long.
    public static let patience: Duration = .seconds(20)
    static let maxAsks = 256

    /// Where the app and its extension meet: the app group's folder, the only place of the person's both may reach.
    public struct Place: Equatable, Sendable {
        public let socket: URL
        /// The one program that may connect.
        public let program: URL

        public init(socket: URL, program: URL) {
            self.socket = socket
            self.program = program
        }
    }

    /// The Info.plist key with the app group, in the app and the extension.
    public static let groupKey = "PercolatorAppGroup"

    /// The socket in this process's app group; nil when it isn't signed for one (macOS would ask the person about another app's data).
    public static func socket(bundle: Bundle = .main) -> URL? {
        guard let group = bundle.object(forInfoDictionaryKey: groupKey) as? String, !group.isEmpty,
              let task = SecTaskCreateFromSelf(nil),
              let groups = SecTaskCopyValueForEntitlement(task, "com.apple.security.application-groups" as CFString, nil) as? [String],
              groups.contains(group) else { return nil }
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)?.appending(path: IssueLinkHelper.socketName)
    }

    struct Question: Codable, Sendable {
        struct Ask: Codable, Sendable {
            var id: Int
            var url: String
            /// The last answer.
            var state: IssueSection?
            var link: String?
        }

        /// Names the scripts that ask (each Safari profile runs its own): a newer request ends their older one.
        var client: String
        var version: String
        var asks: [Ask]
    }

    struct Answer: Codable, Equatable, Sendable {
        var answers: [IssueLinkReply] = []
        /// The app refused, or the request wasn't ours: ask again later, not at once.
        var refused: Bool?
    }

    private let scheme: String
    private let clock: any Clock<Duration>
    private let dial: @Sendable () async throws -> any FrameTransport
    private var waiting: [String: (id: UUID, end: @Sendable () -> Void)] = [:]

    /// `dial`: a started connection to the app.
    public init(scheme: String, clock: any Clock<Duration> = ContinuousClock(), dial: @escaping @Sendable () async throws -> any FrameTransport) {
        self.scheme = scheme
        self.clock = clock
        self.dial = dial
    }

    /// One request of the scripts', as JSON; the JSON they get back.
    public func answer(_ message: Data) async -> Data {
        let answer = if let question = try? JSONDecoder().decode(Question.self, from: message) { await self.answer(question) } else { Answer(refused: true) }
        return (try? JSONEncoder().encode(answer)) ?? Data()
    }

    func answer(_ question: Question) async -> Answer {
        guard question.asks.count <= Self.maxAsks, question.client.utf8.count <= IssueLinkRequest.maxVersion else { return Answer(refused: true) }
        let (events, continuation) = AsyncStream.makeStream(of: Answer.self)
        let end: @Sendable () -> Void = {
            continuation.yield(Answer())
            continuation.finish()
        }
        let id = UUID()
        waiting[question.client]?.end()
        waiting[question.client] = (id, end)
        defer { if waiting[question.client]?.id == id { waiting[question.client] = nil } }

        let known = Dictionary(question.asks.map { ($0.id, IssueLinkReply(id: $0.id, state: $0.state, link: $0.link)) }, uniquingKeysWith: { $1 })
        let relay = IssueLinkRelay(browser: Self.browser, scheme: scheme, clock: clock, dial: dial, reply: { data in
            guard let reply = try? JSONDecoder().decode(IssueLinkReply.self, from: data), let id = reply.id, known[id] != reply else { return }
            continuation.yield(Answer(answers: [reply]))
        })
        var requests = [IssueLinkRequest.hello(version: question.version, browser: nil).data]
        requests += question.asks.map { IssueLinkRequest.ask(id: $0.id, item: IssueLinkRequest.issue(at: $0.url)).data }
        for request in requests where await !relay.receive(request) { return Answer(refused: true) }

        let clock = clock
        return await withTaskGroup(of: Void.self) { group in
            group.addTask {
                await relay.run()
                // Cancelled below once there is an answer; by itself only when the app refuses.
                continuation.yield(Answer(refused: true))
            }
            group.addTask {
                try? await clock.sleep(for: Self.patience)
                end()
            }
            let first = await events.first { _ in true }
            group.cancelAll()
            return first ?? Answer()
        }
    }
}
#endif
