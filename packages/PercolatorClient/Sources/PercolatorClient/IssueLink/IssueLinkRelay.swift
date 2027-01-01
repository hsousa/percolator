#if os(macOS)
import Foundation
import PercolatorProtocol

/// The helper a browser starts (`percolator-issue-link`, #1709, ADR 0076): passes the extension's questions to the app and its
/// answers back, and says the app is closed while it is. Lets nothing else through.
public actor IssueLinkRelay {
    private enum App {
        /// Not tried yet.
        case unknown
        case closed
        case open(AsyncStream<Data>.Continuation)
    }

    public static let retry: Duration = .seconds(2)

    private let browser: String
    private let scheme: String
    private let clock: any Clock<Duration>
    private let dial: @Sendable () async throws -> any FrameTransport
    private let reply: @Sendable (Data) async -> Void
    private var version: String?
    private var asks: [Int: WorkItem] = [:]
    private var app = App.unknown

    /// `dial`: a started connection to the app. `reply`: one message to the extension.
    public init(
        browser: String, scheme: String, clock: any Clock<Duration> = ContinuousClock(),
        dial: @escaping @Sendable () async throws -> any FrameTransport, reply: @escaping @Sendable (Data) async -> Void
    ) {
        self.browser = browser
        self.scheme = scheme
        self.clock = clock
        self.dial = dial
        self.reply = reply
    }

    /// One message of the extension's; false when it isn't one, which ends the helper.
    public func receive(_ message: Data) async -> Bool {
        guard let request = IssueLinkRequest(message) else { return false }
        switch request {
        case .hello(let version, _): self.version = version
        case .ask(let id, let item): asks[id] = item
        }
        switch app {
        case .unknown: break
        case .open(let outbox): outbox.yield(named(request).data)
        case .closed:
            if case .ask(let id, let item?) = request { await reply(IssueLinkReply.closed(id: id, item: item, scheme: scheme).data) }
        }
        return true
    }

    private func named(_ request: IssueLinkRequest) -> IssueLinkRequest {
        guard case .hello(let version, _) = request else { return request }
        return .hello(version: version, browser: browser)
    }

    /// Stays connected to the app, whenever it runs. Returns when the app refuses this helper (it was updated: the browser
    /// then starts the new one; or the browser was turned off) or the task is cancelled.
    public func run() async {
        while !Task.isCancelled {
            if let transport = try? await dial() {
                let welcomed = await follow(transport)
                if !welcomed { return }
            }
            await appIsClosed()
            try? await clock.sleep(for: Self.retry)
        }
    }

    private func appIsClosed() async {
        if case .closed = app { return }
        app = .closed
        for id in asks.keys.sorted() {
            guard let item = asks[id] else { continue }
            await reply(IssueLinkReply.closed(id: id, item: item, scheme: scheme).data)
        }
    }

    /// Until the connection ends; whether the app took it.
    private func follow(_ transport: any FrameTransport) async -> Bool {
        let (messages, outbox) = AsyncStream.makeStream(of: Data.self)
        let writer = Task {
            for await message in messages {
                do { try await transport.send(Frame(kind: .control, payload: message)) } catch { return transport.cancel() }
            }
        }
        defer {
            outbox.finish()
            writer.cancel()
            transport.cancel()
        }
        app = .open(outbox)
        if let version { outbox.yield(IssueLinkRequest.hello(version: version, browser: browser).data) }
        for (id, item) in asks { outbox.yield(IssueLinkRequest.ask(id: id, item: item).data) }
        var welcomed = false
        do {
            for try await frame in transport.frames {
                guard let answer = try? JSONDecoder().decode(IssueLinkReply.self, from: frame.payload) else { break }
                if let welcome = answer.welcome { welcomed = welcome }
                // An answer that crossed with the tab leaving.
                if let id = answer.id, asks[id] != nil { await reply(answer.data) }
            }
        } catch {
            return welcomed
        }
        return welcomed
    }
}
#endif
