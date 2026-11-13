import Foundation
import Network
import Synchronization

/// The harness's HTTP/1.1 listener on `127.0.0.1` (the simulator shares the Mac's loopback): one request per
/// connection, `Content-Length` bodies only, every answer `Connection: close`.
///
/// Loopback alone isn't a boundary (#540): a web page can reach 127.0.0.1 by DNS rebinding. So every request needs
/// `Host: 127.0.0.1:<port>` (exactly one), no `Origin` (browsers always send one on a cross-origin POST), and
/// `Authorization: Bearer <token>` (the token lives only in the port file); otherwise 403/401, before the body is read.
public final class HarnessServer: Sendable {
    /// Bodies past this are refused (a spec is a few hundred bytes).
    static let maxBodyBytes = 64 * 1024
    static let maxHeadBytes = 16 * 1024

    private let listener: NWListener
    private let token: String
    private let handler: @Sendable (HarnessRequest) async -> HarnessResponse
    private let queue = DispatchQueue(label: "percolator.ui-harness.http")
    private let boundPort = Mutex<UInt16>(0)

    public var port: UInt16 { boundPort.withLock { $0 } }

    /// Listens on `port` (0 = any free one) and returns once bound. `token` = the bearer token every request needs.
    public static func start(
        port: UInt16 = 0, token: String, _ handler: @escaping @Sendable (HarnessRequest) async -> HarnessResponse
    ) async throws -> HarnessServer {
        let server = try HarnessServer(port: port, token: token, handler: handler)
        try await server.run()
        return server
    }

    private init(port: UInt16, token: String, handler: @escaping @Sendable (HarnessRequest) async -> HarnessResponse) throws {
        self.token = token
        self.handler = handler
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port) ?? .any)
        listener = try NWListener(using: parameters)
    }

    private func run() async throws {
        let listener = listener
        let queue = queue
        let resumed = Mutex(false)
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return connection.cancel() }
            connection.start(queue: queue)
            Task { await self.serve(connection) }
        }
        try await withCheckedThrowingContinuation { (ready: CheckedContinuation<Void, any Error>) in
            listener.stateUpdateHandler = { [weak self] state in
                let claim = { resumed.withLock { done in defer { done = true }; return !done } }
                switch state {
                case .ready:
                    guard claim() else { return }
                    self?.boundPort.withLock { $0 = listener.port?.rawValue ?? 0 }
                    ready.resume()
                case .failed(let error):
                    if claim() { ready.resume(throwing: error) }
                case .cancelled:
                    if claim() { ready.resume(throwing: CancellationError()) }
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
    }

    public func stop() {
        listener.cancel()
    }

    private func serve(_ connection: NWConnection) async {
        defer { connection.cancel() }
        let response: HarnessResponse
        switch await Self.read(connection, port: port, token: token) {
        case .request(let request): response = await handler(request)
        case .refused(let refusal): response = refusal
        case .tooLarge: response = .error(413, "request too large")
        case .malformed: response = .error(400, "malformed request")
        case .closed: return
        }
        let reason = HTTPURLResponse.localizedString(forStatusCode: response.status).capitalized
        var head = "HTTP/1.1 \(response.status) \(reason)\r\nContent-Length: \(response.body.count)\r\nConnection: close\r\n"
        if !response.body.isEmpty { head += "Content-Type: application/json\r\n" }
        head += "\r\n"
        await withCheckedContinuation { (sent: CheckedContinuation<Void, Never>) in
            connection.send(content: Data(head.utf8) + response.body, completion: .contentProcessed { _ in sent.resume() })
        }
    }

    typealias Header = (name: String, value: String)

    enum ReadResult {
        case request(HarnessRequest)
        case refused(HarnessResponse)
        case tooLarge, malformed, closed
    }

    static func read(_ connection: NWConnection, port: UInt16, token: String) async -> ReadResult {
        var buffer = Data()
        let marker = Data("\r\n\r\n".utf8)
        while buffer.range(of: marker) == nil {
            guard buffer.count <= maxHeadBytes else { return .tooLarge }
            guard let more = await receive(connection) else { return buffer.isEmpty ? .closed : .malformed }
            buffer.append(more)
        }
        let end = buffer.range(of: marker)!
        let head = String(decoding: buffer[buffer.startIndex..<end.lowerBound], as: UTF8.self)
        var body = Data(buffer[end.upperBound...])
        guard case let (request, length, headers)? = parse(head: head) else { return .malformed }
        if let refused = refusal(headers: headers, port: port, token: token) { return .refused(refused) }
        guard length <= maxBodyBytes else { return .tooLarge }
        while body.count < length {
            guard let more = await receive(connection) else { return .malformed }
            body.append(more)
        }
        return .request(HarnessRequest(method: request.method, path: request.path, body: Data(body.prefix(length))))
    }

    /// Nil when the request may reach the handler: exactly one `Host: 127.0.0.1:<port>` and no `Origin` (else 403),
    /// then exactly one `Authorization: Bearer <token>` (else 401).
    static func refusal(headers: [Header], port: UInt16, token: String) -> HarnessResponse? {
        let hosts = headers.filter { $0.name == "host" }.map(\.value)
        guard hosts == ["127.0.0.1:\(port)"] else { return .error(403, "Host must be 127.0.0.1:\(port)") }
        guard !headers.contains(where: { $0.name == "origin" }) else { return .error(403, "cross-origin requests are refused") }
        let authorizations = headers.filter { $0.name == "authorization" }.map(\.value)
        guard authorizations.count == 1, constantTimeEqual(authorizations[0], "Bearer \(token)") else {
            return .error(401, "missing or wrong token")
        }
        return nil
    }

    /// Compares every byte whatever the first mismatch (the length still shows: the token's is public).
    static func constantTimeEqual(_ lhs: String, _ rhs: String) -> Bool {
        let left = Array(lhs.utf8), right = Array(rhs.utf8)
        guard left.count == right.count else { return false }
        return zip(left, right).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }

    /// The request line, `Content-Length` (0 when absent) and every header (name lowercased, value trimmed); nil when
    /// the head isn't HTTP/1.x.
    static func parse(head: String) -> (request: HarnessRequest, length: Int, headers: [Header])? {
        let lines = head.components(separatedBy: "\r\n")
        let parts = lines[0].split(separator: " ")
        guard parts.count == 3, parts[2].hasPrefix("HTTP/1."), parts[1].hasPrefix("/") else { return nil }
        var length = 0
        var headers: [Header] = []
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let header = (name: line[..<colon].lowercased(), value: line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces))
            headers.append(header)
            guard header.name == "content-length" else { continue }
            guard let value = Int(header.value), value >= 0 else { return nil }
            length = value
        }
        return (HarnessRequest(method: String(parts[0]), path: String(parts[1])), length, headers)
    }

    private static func receive(_ connection: NWConnection) async -> Data? {
        await withCheckedContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { data, _, _, error in
                continuation.resume(returning: error == nil && data?.isEmpty == false ? data : nil)
            }
        }
    }
}
