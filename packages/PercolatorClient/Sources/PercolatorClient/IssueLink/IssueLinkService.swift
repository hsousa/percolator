#if os(macOS)
import Foundation
import Observation
import PercolatorProtocol

/// The app's side of the issue extensions (#1709, ADR 0076): tells each tab's section the session of its issue, over every host
/// the app knows, and keeps it current. Read-only: nothing that arrives here changes anything.
@MainActor @Observable public final class IssueLinkService {
    /// An extension's last connection.
    public struct Seen: Codable, Equatable, Sendable {
        public var version: String
        public var at: Date
    }

    /// Browser ids with an extension connected now.
    public var connected: Set<String> { Set(connections.values.compactMap(\.browser)) }
    /// By browser id, kept across launches.
    public private(set) var seen: [String: Seen]

    public static let seenKey = "issue-extensions-seen"
    /// The browsers that are on: another's connection ends.
    public var allowed = Set(ChromiumBrowser.all.map(\.id)) {
        didSet {
            for connection in connections.values where !connection.isSafari && connection.browser.map({ !allowed.contains($0) }) ?? false {
                // Said, or the helper would take it for an app that quit and wait for it.
                connection.outbox.yield(IssueLinkReply(welcome: false).data)
                connection.outbox.finish()
            }
        }
    }

    static let maxConnections = 16
    static let maxAsks = 256
    /// A burst of session updates becomes one.
    static let pause: Duration = .milliseconds(200)

    private struct Connection {
        /// Came over Safari's own socket: Safari's switch decides, and its extension is the app's own copy, so never outdated.
        let isSafari: Bool
        var browser: String?
        var version: String?
        var asks: [Int: WorkItem] = [:]
        var sent: [Int: IssueLinkReply] = [:]
        let outbox: AsyncStream<Data>.Continuation
    }

    private var connections: [UUID: Connection] = [:]
    /// The version the app ships (`version_name` in the extension's manifest); nil: unknown, so never outdated.
    public let shippedVersion: String?
    @ObservationIgnored private let hosts: HostsStore
    @ObservationIgnored private let scheme: String
    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored private var refreshing: Task<Void, Never>?
    @ObservationIgnored private var listener: IssueLinkListener?
    @ObservationIgnored private var safariListener: IssueLinkListener?

    /// `defaults`: where `seen` is kept; nil: memory only.
    public init(
        hosts: HostsStore, scheme: String, shippedVersion: String?, clock: any Clock<Duration> = ContinuousClock(), defaults: UserDefaults?
    ) {
        self.hosts = hosts
        self.scheme = scheme
        self.shippedVersion = shippedVersion
        self.clock = clock
        self.defaults = defaults
        seen = defaults?.data(forKey: Self.seenKey).flatMap { try? JSONDecoder().decode([String: Seen].self, from: $0) } ?? [:]
    }

    /// The `version_name` of the extension in `folder`.
    public static func version(ofExtensionAt folder: URL) -> String? {
        struct Manifest: Decodable {
            var version_name: String? // swiftlint:disable:this identifier_name - Chromium's key
        }
        guard let data = try? Data(contentsOf: folder.appending(path: "manifest.json")) else { return nil }
        return (try? JSONDecoder().decode(Manifest.self, from: data))?.version_name
    }

    public var isListening: Bool { listener != nil }

    public func listen(socket: URL, helper: URL) throws {
        guard listener == nil else { return }
        listener = try IssueLinkListener(socket: socket, helper: helper) { [weak self] transport in
            Task { @MainActor in
                guard let self, self.isListening else { return transport.cancel() }
                await self.serve(transport)
            }
        }
    }

    public func stop() {
        listener?.cancel()
        listener = nil
        for connection in connections.values where !connection.isSafari { connection.outbox.finish() }
    }

    public var isListeningToSafari: Bool { safariListener != nil }

    /// As long as the app runs: whether Safari's extension is on is Safari's (ADR 0077).
    public func listen(toSafariAt place: SafariIssueLink.Place) throws {
        guard safariListener == nil else { return }
        safariListener = try IssueLinkListener(socket: place.socket, helper: place.program) { [weak self] transport in
            Task { @MainActor in
                guard let self else { return transport.cancel() }
                await self.serve(transport, isSafari: true)
            }
        }
    }

    /// One helper's connection, until it ends.
    func serve(_ transport: any FrameTransport, isSafari: Bool = false) async {
        defer { transport.cancel() }
        guard connections.values.count(where: { $0.isSafari == isSafari }) < Self.maxConnections, (try? await transport.start()) != nil else { return }
        let id = UUID()
        let (messages, outbox) = AsyncStream.makeStream(of: Data.self)
        connections[id] = Connection(isSafari: isSafari, outbox: outbox)
        let writer = Task {
            for await message in messages {
                do { try await transport.send(Frame(kind: .control, payload: message)) } catch { break }
            }
            transport.cancel()
        }
        do {
            for try await frame in transport.frames {
                guard let request = IssueLinkRequest(frame.payload), take(request, from: id) else { break }
            }
        } catch {
            // A lost connection ends like a closed one.
        }
        outbox.finish()
        writer.cancel()
        connections[id] = nil
    }

    /// False: more than an extension ever asks.
    private func take(_ request: IssueLinkRequest, from id: UUID) -> Bool {
        switch request {
        case .hello(let version, let browser):
            let isSafari = connections[id]?.isSafari == true
            guard let browser, isSafari ? browser == SafariIssueLink.browser : allowed.contains(browser) else { return false }
            connections[id]?.outbox.yield(IssueLinkReply(welcome: true).data)
            connections[id]?.browser = browser
            connections[id]?.version = version
            // Safari's asks anew every few seconds, and Settings reads its state from Safari.
            if isSafari { break }
            seen[browser] = Seen(version: version, at: Date())
            defaults?.set(try? JSONEncoder().encode(seen), forKey: Self.seenKey)
        case .ask(let tab, let item):
            guard item == nil || (connections[id]?.asks.count ?? 0) < Self.maxAsks else { return false }
            connections[id]?.asks[tab] = item
            connections[id]?.sent[tab] = nil
        }
        refresh()
        return true
    }

    public func isOutdated(_ version: String) -> Bool { shippedVersion.map { $0 != version } ?? false }

    /// Sends every section that changed, and again after the next change to what they were made from.
    private func refresh() {
        guard connections.values.contains(where: { !$0.asks.isEmpty }) else { return }
        withObservationTracking {
            let facts = HostSessions(hosts), isSettled = hosts.linksSettled
            for (id, connection) in connections {
                for (tab, item) in connection.asks {
                    // Right after launch: a host that hasn't answered may have its session.
                    guard isSettled || facts.session(on: item) != nil else { continue }
                    let reply = reply(to: tab, about: item, isOutdated: !connection.isSafari && connection.version.map(isOutdated) ?? true, facts: facts)
                    guard connection.sent[tab] != reply else { continue }
                    connections[id]?.sent[tab] = reply
                    connection.outbox.yield(reply.data)
                }
            }
        } onChange: { [weak self] in
            Task { @MainActor in self?.refreshSoon() }
        }
    }

    private func refreshSoon() {
        guard refreshing == nil else { return }
        let clock = clock
        refreshing = Task { [weak self] in
            try? await clock.sleep(for: Self.pause)
            guard let self else { return }
            refreshing = nil
            refresh()
        }
    }

    private func reply(to tab: Int, about item: WorkItem, isOutdated: Bool, facts: HostSessions) -> IssueLinkReply {
        var state = IssueSection(item, in: nil, among: facts.sessions, isOffline: { facts.offline.contains($0.id) })
        if isOutdated { state.notice = "Update Percolator’s extension: reload it, then this page." }
        let link = facts.session(on: item).map { AppURLRoute.sessionURL($0.id, scheme: scheme) } ?? AppURLRoute.issueURL(item, scheme: scheme)
        return IssueLinkReply(id: tab, state: state, link: link.absoluteString)
    }
}
#endif
