import Foundation
import os
import PercolatorProtocol
import Synchronization

/// Why a picture isn't shown.
enum PanelImageProblem: Error, Equatable, Sendable {
    /// The address breaks a rule: another try gives the same.
    case refused(String)
    case failed(String)

    var image: PanelImage {
        switch self {
        case .refused(let message): PanelImage(state: .refused, message: message)
        case .failed(let message): PanelImage(state: .failed, message: message)
        }
    }
}

/// THE fetch of a remote picture (ADR 0071): https to public hosts only, checked for the address and for each of at most
/// `maxRedirects` redirects; no cookies, credentials or cache. A panel's headers go to the first address's host alone: a
/// redirect to another host drops them for good. The bytes are judged and shrunk by `PanelImagePicture`. Logs name the host
/// and the reason, never the address or a header. Whether the person allowed the host is `PanelService`'s to check.
struct PanelImageFetcher: Sendable {
    static let maxRedirects = 3
    static let maxDownload = 20 * 1024 * 1024
    static let budget: Duration = .seconds(20)
    static let accept = "image/png,image/jpeg,image/webp,image/heic,image/gif"
    static let privateMessage = "It's on a private network"
    static let addressMessage = "Only https addresses are loaded"
    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "panelImage")

    var userAgent = "Percolator (panel image)"
    var reach: @Sendable (String) async -> AddressPolicy.Reach = { await AddressPolicy.reach($0) }
    var configuration: URLSessionConfiguration = PanelImageFetcher.sessionConfiguration()
    var clock: any Clock<Duration> = ContinuousClock()
    var downloadLimit = PanelImageFetcher.maxDownload

    static func sessionConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 20
        return configuration
    }

    /// The picture at `url`, ready to send.
    func fetch(_ url: URL, headers: [String: String] = [:]) async throws -> Data {
        do {
            let data = try await withThrowingTaskGroup(of: Data.self) { group in
                group.addTask { try await download(url, headers: headers) }
                group.addTask { [clock] in
                    try await clock.sleep(for: Self.budget)
                    throw PanelImageProblem.failed("It took too long")
                }
                defer { group.cancelAll() }
                guard let first = try await group.next() else { throw PanelImageProblem.failed("It couldn't be loaded") }
                return first
            }
            return try await PanelImagePicture.prepared(data)
        } catch {
            if Task.isCancelled { throw CancellationError() }
            let problem = error as? PanelImageProblem ?? .failed((error as? URLError)?.code == .timedOut ? "It took too long" : "It couldn't be loaded")
            Self.logger.info("No image from \(PanelImageAddress.host(of: url) ?? "?", privacy: .public): \(problem.image.message ?? "", privacy: .public)")
            throw problem
        }
    }

    /// Nil when `url` may be asked for.
    static func refusal(of url: URL, reach: @Sendable (String) async -> AddressPolicy.Reach) async -> PanelImageProblem? {
        guard PanelImageAddress.host(of: url) != nil else { return .refused(addressMessage) }
        guard AddressPolicy.allowsURL(url), let host = GenericLinkProvider.lookupHost(url) else { return .refused(privateMessage) }
        switch await reach(host) {
        case .isPublic: return nil
        case .refused: return .refused(privateMessage)
        case .unresolved: return .failed("Its server wasn't found")
        }
    }

    private func download(_ url: URL, headers: [String: String]) async throws -> Data {
        if let refusal = await Self.refusal(of: url, reach: reach) { throw refusal }
        try Task.checkCancellation()
        let delegate = PanelImageDownload(reach: reach, base: base, headers: headers, host: PanelImageAddress.host(of: url), limit: downloadLimit)
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        // Breaks the session's hold of its delegate.
        defer { session.invalidateAndCancel() }
        return try await delegate.data(from: session.dataTask(with: Self.request(url, base: base, headers: headers)))
    }

    private var base: [String: String] { ["User-Agent": userAgent, "Accept": Self.accept] }

    fileprivate static func request(_ url: URL, base: [String: String], headers: [String: String]) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.httpShouldHandleCookies = false
        for (name, value) in base { request.setValue(value, forHTTPHeaderField: name) }
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        return request
    }
}

/// One download: the redirect rules, the status and the size limit.
private final class PanelImageDownload: NSObject, URLSessionDataDelegate, Sendable {
    private struct State {
        var redirects = 0
        /// The panel's headers, until a redirect leaves their host.
        var headers: [String: String]
        var problem: PanelImageProblem?
        var data = Data()
        var waiting: CheckedContinuation<Data, any Error>?
    }

    private let state: Mutex<State>
    private let reach: @Sendable (String) async -> AddressPolicy.Reach
    private let base: [String: String]
    private let host: String?
    private let limit: Int

    init(reach: @escaping @Sendable (String) async -> AddressPolicy.Reach, base: [String: String], headers: [String: String], host: String?, limit: Int) {
        state = Mutex(State(headers: headers))
        self.reach = reach
        self.base = base
        self.host = host
        self.limit = limit
    }

    func data(from task: URLSessionDataTask) async throws -> Data {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                state.withLock { $0.waiting = continuation }
                // A task cancelled before this still reports its end.
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    private func stop(_ task: URLSessionTask, _ problem: PanelImageProblem) {
        state.withLock { if $0.problem == nil { $0.problem = problem } }
        task.cancel()
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest
    ) async -> URLRequest? {
        let count = state.withLock { state in
            state.redirects += 1
            return state.redirects
        }
        guard count <= PanelImageFetcher.maxRedirects, let url = request.url else {
            stop(task, .failed("Its address redirects too often"))
            return nil
        }
        if let refusal = await PanelImageFetcher.refusal(of: url, reach: reach) {
            stop(task, refusal)
            return nil
        }
        let headers = state.withLock { state in
            if PanelImageAddress.host(of: url) != host { state.headers = [:] }
            return state.headers
        }
        // Built anew: the system's copy of the request carries the headers on to any host.
        return PanelImageFetcher.request(url, base: base, headers: headers)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse) async -> URLSession.ResponseDisposition {
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            stop(dataTask, .failed("Its server answered \((response as? HTTPURLResponse)?.statusCode ?? 0)"))
            return .cancel
        }
        guard http.expectedContentLength <= Int64(limit) else {
            stop(dataTask, .failed("It's too large"))
            return .cancel
        }
        return .allow
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        // The bytes as decoded: a compressed answer can't pass the limit by its length.
        let isOver = state.withLock { state in
            guard state.data.count + data.count <= limit else { return true }
            state.data.append(data)
            return false
        }
        if isOver { stop(dataTask, .failed("It's too large")) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let (waiting, result) = state.withLock { state -> (CheckedContinuation<Data, any Error>?, Result<Data, any Error>) in
            defer { state.waiting = nil }
            if let problem = state.problem { return (state.waiting, .failure(problem)) }
            if let error { return (state.waiting, .failure(error)) }
            return (state.waiting, .success(state.data))
        }
        waiting?.resume(with: result)
    }
}
