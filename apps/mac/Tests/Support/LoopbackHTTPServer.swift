import CryptoKit
import Foundation
import Network
import Synchronization

/// A small HTTP/1.1 server on `127.0.0.1:any` for tunnel tests: keep-alive, bodies of any size produced chunk by chunk
/// (each chunk after the previous send completed, so a slow reader slows it), `Connection: close`, and a WebSocket echo.
/// Counts what it saw so a test can check connection reuse, leaks and backpressure.
final class LoopbackHTTPServer: Sendable {
    struct Request: Sendable {
        var method: String
        var path: String
        var headers: [String: String]
        var body: Data
    }

    enum Reply: Sendable {
        case body(Data, status: Int = 200, headers: [String: String] = [:])
        /// `bytes` bytes of `fill`, `Content-Length` framed.
        case stream(bytes: Int, fill: UInt8)
        case webSocketEcho

        static func text(_ text: String, type: String = "text/plain; charset=utf-8", headers: [String: String] = [:]) -> Reply {
            .body(Data(text.utf8), status: 200, headers: headers.merging(["Content-Type": type]) { $1 })
        }
    }

    struct Stats: Sendable {
        var accepted = 0
        var open = 0
        var requests = 0
        /// Bytes the kernel accepted from this server's sends.
        var bytesSent = 0
    }

    private let listener: NWListener
    private let handler: @Sendable (Request) -> Reply
    private let stats = Mutex(Stats())
    private let boundPort = Mutex<UInt16>(0)
    private let live = Mutex<[UUID: NWConnection]>([:])
    private let queue = DispatchQueue(label: "percolator.test.http")

    var port: UInt16 { boundPort.withLock { $0 } }
    var snapshot: Stats { stats.withLock { $0 } }

    private init(handler: @escaping @Sendable (Request) -> Reply) throws {
        self.handler = handler
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
    }

    static func start(_ handler: @escaping @Sendable (Request) -> Reply) async throws -> LoopbackHTTPServer {
        let server = try LoopbackHTTPServer(handler: handler)
        try await server.run()
        return server
    }

    private func run() async throws {
        let once = ResumeOnceBox()
        let nw = listener
        nw.newConnectionHandler = { [weak self] connection in
            guard let self else { connection.cancel(); return }
            Task { await self.serve(connection) }
        }
        try await withCheckedThrowingContinuation { (ready: CheckedContinuation<Void, any Error>) in
            nw.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    if once.claim() { self?.boundPort.withLock { $0 = nw.port?.rawValue ?? 0 }; ready.resume() }
                case .failed(let error):
                    if once.claim() { ready.resume(throwing: error) }
                default:
                    break
                }
            }
            nw.start(queue: queue)
        }
    }

    func stop() {
        listener.cancel()
        let all = live.withLock { l -> [NWConnection] in defer { l = [:] }; return Array(l.values) }
        for connection in all { connection.cancel() }
    }

    // MARK: Connections

    /// Reads one connection's bytes; only its own task touches it.
    private final class Reader {
        let connection: NWConnection
        var buffer = Data()
        init(_ connection: NWConnection) { self.connection = connection }

        func fill(to count: Int) async -> Bool {
            while buffer.count < count {
                guard let more = await Self.receive(connection) else { return false }
                buffer.append(more)
            }
            return true
        }

        func consume(_ count: Int) -> Data {
            let taken = Data(buffer.prefix(count))
            buffer = Data(buffer.dropFirst(count))
            return taken
        }

        func head() async -> String? {
            let marker = Data("\r\n\r\n".utf8)
            while buffer.range(of: marker) == nil {
                guard let more = await Self.receive(connection) else { return nil }
                buffer.append(more)
            }
            let end = buffer.range(of: marker)!
            let text = String(decoding: buffer[buffer.startIndex..<end.lowerBound], as: UTF8.self)
            _ = consume(end.upperBound - buffer.startIndex)
            return text
        }

        static func receive(_ connection: NWConnection) async -> Data? {
            await withCheckedContinuation { continuation in
                connection.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { data, _, _, error in
                    continuation.resume(returning: error == nil && data?.isEmpty == false ? data : nil)
                }
            }
        }
    }

    private func serve(_ connection: NWConnection) async {
        let id = UUID()
        connection.start(queue: queue)
        live.withLock { $0[id] = connection }
        stats.withLock { $0.accepted += 1; $0.open += 1 }
        defer {
            stats.withLock { $0.open -= 1 }
            live.withLock { $0[id] = nil }
            connection.cancel()
        }
        let reader = Reader(connection)
        while let request = await readRequest(reader) {
            stats.withLock { $0.requests += 1 }
            switch handler(request) {
            case .body(let body, let status, let headers):
                var head = "HTTP/1.1 \(status) OK\r\nContent-Length: \(body.count)\r\n"
                for (name, value) in headers { head += "\(name): \(value)\r\n" }
                head += "\r\n"
                guard await send(connection, Data(head.utf8) + body) else { return }
                if headers["Connection"]?.lowercased() == "close" { return }
            case .stream(let bytes, let fill):
                guard await send(connection, Data("HTTP/1.1 200 OK\r\nContent-Length: \(bytes)\r\n\r\n".utf8)) else { return }
                var remaining = bytes
                let chunk = Data(repeating: fill, count: 64 * 1024)
                while remaining > 0 {
                    let part = chunk.prefix(min(remaining, chunk.count))
                    guard await send(connection, Data(part)) else { return }
                    remaining -= part.count
                }
            case .webSocketEcho:
                await echoWebSocket(reader, request: request)
                return
            }
        }
    }

    private func readRequest(_ reader: Reader) async -> Request? {
        guard let head = await reader.head() else { return nil }
        let lines = head.components(separatedBy: "\r\n")
        let parts = lines[0].split(separator: " ")
        guard parts.count >= 2 else { return nil }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let length = Int(headers["content-length"] ?? "") ?? 0
        guard await reader.fill(to: length) else { return nil }
        return Request(method: String(parts[0]), path: String(parts[1]), headers: headers, body: reader.consume(length))
    }

    private func send(_ connection: NWConnection, _ data: Data) async -> Bool {
        let ok = await withCheckedContinuation { continuation in
            connection.send(content: data, completion: .contentProcessed { continuation.resume(returning: $0 == nil) })
        }
        if ok { stats.withLock { $0.bytesSent += data.count } }
        return ok
    }

    // MARK: WebSocket echo

    private func echoWebSocket(_ reader: Reader, request: Request) async {
        guard let key = request.headers["sec-websocket-key"] else { return }
        let accept = Data(Insecure.SHA1.hash(data: Data((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8))).base64EncodedString()
        let head = "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: \(accept)\r\n\r\n"
        guard await send(reader.connection, Data(head.utf8)) else { return }
        while let frame = await readFrame(reader) {
            switch frame.opcode {
            case 0x8:
                _ = await send(reader.connection, Self.encode(opcode: 0x8, payload: frame.payload))
                return
            case 0x9:
                _ = await send(reader.connection, Self.encode(opcode: 0xA, payload: frame.payload))
            case 0x1, 0x2:
                guard await send(reader.connection, Self.encode(opcode: frame.opcode, payload: frame.payload)) else { return }
            default:
                continue
            }
        }
    }

    private func readFrame(_ reader: Reader) async -> (opcode: UInt8, payload: Data)? {
        guard await reader.fill(to: 2) else { return nil }
        let first = reader.buffer[reader.buffer.startIndex]
        let second = reader.buffer[reader.buffer.startIndex + 1]
        let masked = second & 0x80 != 0
        var length = Int(second & 0x7F)
        var headerLength = 2
        if length == 126 {
            guard await reader.fill(to: 4) else { return nil }
            let base = reader.buffer.startIndex
            length = Int(reader.buffer[base + 2]) << 8 | Int(reader.buffer[base + 3])
            headerLength = 4
        } else if length == 127 {
            guard await reader.fill(to: 10) else { return nil }
            let base = reader.buffer.startIndex
            length = (2..<10).reduce(0) { $0 << 8 | Int(reader.buffer[base + $1]) }
            headerLength = 10
        }
        let maskLength = masked ? 4 : 0
        guard await reader.fill(to: headerLength + maskLength + length) else { return nil }
        let whole = reader.consume(headerLength + maskLength + length)
        let key = masked ? Array(whole[headerLength..<(headerLength + 4)]) : []
        var payload = Data(whole[(headerLength + maskLength)...])
        if masked { for index in payload.indices { payload[index] ^= key[(index - payload.startIndex) % 4] } }
        return (first & 0x0F, payload)
    }

    private static func encode(opcode: UInt8, payload: Data) -> Data {
        var frame = Data([0x80 | opcode])
        if payload.count < 126 {
            frame.append(UInt8(payload.count))
        } else if payload.count <= 0xFFFF {
            frame.append(126)
            frame.append(contentsOf: [UInt8(payload.count >> 8), UInt8(payload.count & 0xFF)])
        } else {
            frame.append(127)
            frame.append(contentsOf: (0..<8).map { UInt8(truncatingIfNeeded: payload.count >> (8 * (7 - $0))) })
        }
        return frame + payload
    }
}

/// `ResumeOnce` lives in PercolatorProtocol; the Mac test target gets its own copy of this file, so keep it self-contained.
final class ResumeOnceBox: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func claim() -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !done else { return false }
        done = true
        return true
    }
}

/// A TCP listener that accepts and holds connections without reading until `startReading()`, to show upstream backpressure.
final class TCPSink: Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "percolator.test.sink")
    private let boundPort = Mutex<UInt16>(0)
    private let connections = Mutex<[NWConnection]>([])
    private let received = Mutex(0)
    var port: UInt16 { boundPort.withLock { $0 } }
    var receivedBytes: Int { received.withLock { $0 } }

    static func start() async throws -> TCPSink {
        let sink = try TCPSink()
        try await sink.run()
        return sink
    }

    private init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
    }

    private func run() async throws {
        let once = ResumeOnceBox()
        let nw = listener
        nw.newConnectionHandler = { [weak self] connection in
            connection.start(queue: self?.queue ?? .main)
            self?.connections.withLock { $0.append(connection) }
        }
        try await withCheckedThrowingContinuation { (ready: CheckedContinuation<Void, any Error>) in
            nw.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready: if once.claim() { self?.boundPort.withLock { $0 = nw.port?.rawValue ?? 0 }; ready.resume() }
                case .failed(let error): if once.claim() { ready.resume(throwing: error) }
                default: break
                }
            }
            nw.start(queue: queue)
        }
    }

    func startReading() {
        for connection in connections.withLock({ $0 }) { read(connection) }
    }

    private func read(_ connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 256 * 1024) { [weak self] data, _, _, error in
            guard error == nil, let data, !data.isEmpty else { return }
            self?.received.withLock { $0 += data.count }
            self?.read(connection)
        }
    }

    func stop() {
        listener.cancel()
        for connection in connections.withLock({ $0 }) { connection.cancel() }
    }
}
