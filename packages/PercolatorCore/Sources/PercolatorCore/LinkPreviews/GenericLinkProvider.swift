import CoreFoundation
import Foundation
import os
import PercolatorProtocol
import Synchronization

/// Last provider: fetches a page's `<head>` over a cookie-free, cache-free session and reads its title/description.
/// SSRF guards: URL rules + public-address check before the request and on every redirect (≤3). Always returns a preview
/// or throws `previewUnavailable` (caller cancellation throws `CancellationError`).
struct GenericLinkProvider: LinkPreviewProvider {
    static let budget: Duration = .seconds(5)
    static let maxBodyBytes = 512 * 1024
    static let maxRedirects = 3
    static let accept = "text/html,application/xhtml+xml"
    private static let htmlTypes: Set<String> = ["text/html", "application/xhtml+xml"]
    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "linkPreview")

    let enabled: @Sendable () -> Bool
    let isAllowedHost: @Sendable (String) async -> Bool
    let configuration: URLSessionConfiguration
    let userAgent: String
    let now: @Sendable () -> Date
    let fetchBudget: Duration
    let bodyCap: Int

    init(
        enabled: @escaping @Sendable () -> Bool,
        isAllowedHost: @escaping @Sendable (String) async -> Bool = AddressPolicy.resolvesPublic,
        configuration: URLSessionConfiguration = GenericLinkProvider.sessionConfiguration(),
        userAgent: String, now: @escaping @Sendable () -> Date = Date.init,
        budget: Duration = GenericLinkProvider.budget, maxBodyBytes: Int = GenericLinkProvider.maxBodyBytes
    ) {
        self.enabled = enabled
        self.isAllowedHost = isAllowedHost
        self.configuration = configuration
        self.userAgent = userAgent
        self.now = now
        fetchBudget = budget
        bodyCap = maxBodyBytes
    }

    static func sessionConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 5
        configuration.timeoutIntervalForResource = 5
        configuration.httpAdditionalHeaders = ["Accept": accept]
        return configuration
    }

    static func unavailable(_ message: String) -> ProtocolError { ProtocolError(code: .previewUnavailable, message: message) }

    /// The host as `AddressPolicy.resolvesPublic` wants it: punycode for IDNs, no IPv6 brackets.
    static func lookupHost(_ url: URL) -> String? {
        guard var host = url.host(percentEncoded: false) else { return nil }
        if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        return host.isEmpty ? nil : host
    }

    func preview(for url: URL) async throws -> LinkPreview? {
        try Task.checkCancellation()
        guard enabled() else { throw Self.unavailable("generic previews disabled") }
        guard AddressPolicy.allowsURL(url), let host = Self.lookupHost(url) else { throw Self.unavailable("URL not allowed") }
        let budget = fetchBudget
        do {
            return try await withThrowingTaskGroup(of: LinkPreview.self) { group in
                group.addTask { try await fetch(url, host: host) }
                group.addTask {
                    try await Task.sleep(for: budget)
                    throw Self.unavailable("timed out")
                }
                defer { group.cancelAll() }
                guard let first = try await group.next() else { throw Self.unavailable("no result") }
                return first
            }
        } catch {
            // The children see cancellation as URLError.cancelled or CancellationError; the caller gets one shape.
            if Task.isCancelled { throw CancellationError() }
            if let error = error as? ProtocolError {
                Self.logger.info("generic preview failed for \(host, privacy: .public): \(error.message, privacy: .public)")
                throw error
            }
            let reason = (error as? URLError)?.code == .timedOut ? "timed out" : "fetch failed"
            Self.logger.info("generic fetch \(reason, privacy: .public) for \(host, privacy: .public)")
            throw Self.unavailable(reason)
        }
    }

    private func fetch(_ url: URL, host: String) async throws -> LinkPreview {
        guard await isAllowedHost(host) else { throw Self.unavailable("host not allowed") }
        try Task.checkCancellation()
        let guardDelegate = RedirectGuard(isAllowedHost: isAllowedHost)
        let session = URLSession(configuration: configuration, delegate: guardDelegate, delegateQueue: nil)
        // Cancels whatever is still streaming (the body past `</head>` or the cap) and breaks the delegate retain.
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.httpShouldHandleCookies = false
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(Self.accept, forHTTPHeaderField: "Accept")

        let data: Data
        let response: URLResponse
        do {
            let (bytes, received) = try await session.bytes(for: request)
            response = received
            if let refusal = guardDelegate.refusal { throw Self.unavailable(refusal) }
            data = try await Self.readHead(bytes, cap: bodyCap)
        } catch {
            if let refusal = guardDelegate.refusal { throw Self.unavailable(refusal) }
            throw error
        }
        if let refusal = guardDelegate.refusal { throw Self.unavailable(refusal) }
        guard let http = response as? HTTPURLResponse else { throw Self.unavailable("not HTTP") }
        guard (200..<300).contains(http.statusCode) else { throw Self.unavailable("HTTP \(http.statusCode)") }
        guard let mime = http.mimeType?.lowercased(), Self.htmlTypes.contains(mime) else { throw Self.unavailable("not HTML") }

        let meta = HTMLHeadParser.parse(Self.decode(data, textEncodingName: http.textEncodingName))
        guard let title = meta.title, !title.isEmpty else { throw Self.unavailable("no title") }
        // IDN hosts stay punycode in the subtitle: Foundation has no public IDNA decode, and punycode cannot be a homograph.
        return LinkPreview(
            url: url.absoluteString, kind: .generic, title: title, subtitle: meta.siteName ?? url.host(percentEncoded: false),
            detail: meta.description, author: meta.author, fetchedAt: now()
        )
    }

    /// Reads up to `cap` bytes, stopping as soon as `</head` followed by `>` or whitespace arrives (checked on each such
    /// byte, so a short head followed by a stalled body returns at once). The result ends before `</head`.
    private static func readHead(_ bytes: URLSession.AsyncBytes, cap: Int) async throws -> Data {
        var data = Data()
        data.reserveCapacity(64 * 1024)
        for try await byte in bytes {
            data.append(byte)
            if isHeadCloseTerminator(byte), endsWithHeadClose(data) {
                return data.prefix(data.count - headClose.count - 1)
            }
            if data.count >= cap { break }
        }
        return data
    }

    private static let headClose = Array("</head".utf8)

    private static func isHeadCloseTerminator(_ byte: UInt8) -> Bool {
        byte == UInt8(ascii: ">") || byte == 0x20 || byte == 0x09 || byte == 0x0a || byte == 0x0c || byte == 0x0d
    }

    /// The bytes before the last one are `</head`, case-insensitive.
    private static func endsWithHeadClose(_ data: Data) -> Bool {
        guard data.count > headClose.count else { return false }
        let start = data.count - 1 - headClose.count
        for (offset, expected) in headClose.enumerated() {
            let byte = data[start + offset]
            if (byte >= 0x41 && byte <= 0x5a ? byte | 0x20 : byte) != expected { return false }
        }
        return true
    }

    /// Header charset, else `<meta charset>` in the first 1024 bytes, else UTF-8 (lossy).
    static func decode(_ data: Data, textEncodingName: String?) -> String {
        var encoding: String.Encoding?
        if let name = textEncodingName {
            let cf = CFStringConvertIANACharSetNameToEncoding(name as CFString)
            if cf != kCFStringEncodingInvalidId { encoding = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf)) }
        }
        let resolved = encoding ?? HTMLHeadParser.declaredCharset(in: data.prefix(1024)) ?? .utf8
        // The body cap can split a multi-byte character: retry without up to 3 trailing bytes before going lossy.
        for drop in 0...min(3, data.count) {
            if let text = String(data: data.dropLast(drop), encoding: resolved) { return text }
        }
        return String(decoding: data, as: UTF8.self)
    }
}

/// Session delegate re-running the URL rules and the address guard on every redirect; more than `maxRedirects` refused.
/// A refusal returns nil and cancels the task, so the fetch fails fast instead of reading the 3xx.
final class RedirectGuard: NSObject, URLSessionTaskDelegate, Sendable {
    private struct State {
        var count = 0
        var refusal: String?
    }
    private let state = Mutex(State())
    private let isAllowedHost: @Sendable (String) async -> Bool

    init(isAllowedHost: @escaping @Sendable (String) async -> Bool) {
        self.isAllowedHost = isAllowedHost
    }

    var refusal: String? { state.withLock { $0.refusal } }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        let count = state.withLock { state in
            state.count += 1
            return state.count
        }
        let reason: String? = if count > GenericLinkProvider.maxRedirects {
            "too many redirects"
        } else if let url = request.url, AddressPolicy.allowsURL(url), let host = GenericLinkProvider.lookupHost(url) {
            await isAllowedHost(host) ? nil : "redirect host not allowed"
        } else {
            "redirect URL not allowed"
        }
        guard let reason else { return request }
        state.withLock { state in
            if state.refusal == nil { state.refusal = reason }
        }
        task.cancel()
        return nil
    }
}
