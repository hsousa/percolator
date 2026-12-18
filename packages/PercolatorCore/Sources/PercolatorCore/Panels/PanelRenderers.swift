import Foundation
import PercolatorProtocol

/// The Mac app connections that can draw panel pictures, and the pictures asked of them (#1427, ADR 0052). A renderer is
/// a welcomed person connection of a Mac app at 211 or later (`DaemonServer` adds it). A picture goes to one of them: the
/// most recently heard local one, else the most recently heard remote one; never retried on another. Each ask carries a
/// single-use token its answer must bring back from that same connection; it ends at the answer, the connection's end,
/// `timeout` on the injected clock, the asker's cancellation, or `stop()`, whichever comes first.
public actor PanelRenderers {
    /// Sends one `panel.render` envelope on its connection.
    typealias Send = @Sendable (PanelRender) async throws -> Void

    /// Why no picture came: one line `panel_check` shows the agent.
    enum Problem: Error, Equatable, Sendable {
        case noMac, unreachable, disconnected, timedOut, failed(String), badPicture, stopping

        var message: String {
            switch self {
            case .noMac: "No Mac app is connected to this host to draw it"
            case .unreachable: "Couldn't reach the Mac app to draw it"
            case .disconnected: "The Mac app disconnected before it drew it"
            case .timedOut: "The Mac app didn't draw it in time"
            case .failed(let reason): "The Mac app couldn't draw it: \(reason)"
            case .badPicture: "The Mac app's picture wasn't a PNG"
            case .stopping: "Percolator is stopping"
            }
        }
    }

    static let defaultTimeout: Duration = .seconds(10)
    /// The longest reason from a Mac kept in a `Problem.failed`.
    static let maxReasonLength = 200
    private static let pngSignature = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

    private struct Renderer {
        var isLocal: Bool
        /// Order of the last request heard from it (higher = more recent).
        var heard: UInt64
        var send: Send
    }

    private struct Pending {
        var connection: UUID
        var continuation: CheckedContinuation<Result<Data, Problem>, Never>
        var timer: Task<Void, Never>?
    }

    private let clock: any Clock<Duration>
    private let timeout: Duration
    private var renderers: [UUID: Renderer] = [:]
    private var pending: [String: Pending] = [:]
    private var tick: UInt64 = 0
    private var stopped = false

    init(clock: any Clock<Duration> = ContinuousClock(), timeout: Duration = PanelRenderers.defaultTimeout) {
        self.clock = clock
        self.timeout = timeout
    }

    /// `connection` can draw from now on, until `remove`.
    func add(_ connection: UUID, isLocal: Bool, send: @escaping Send) {
        tick += 1
        renderers[connection] = Renderer(isLocal: isLocal, heard: tick, send: send)
    }

    /// A request came from `connection`: it is the most recently heard now.
    func heard(_ connection: UUID) {
        guard renderers[connection] != nil else { return }
        tick += 1
        renderers[connection]?.heard = tick
    }

    /// `connection` is closing: it draws nothing more, and what it was asked fails at once.
    func remove(_ connection: UUID) {
        renderers[connection] = nil
        for (token, entry) in pending where entry.connection == connection { finish(token, .failure(.disconnected)) }
    }

    /// Fails every ask in flight; nothing is asked after it.
    func stop() {
        stopped = true
        for token in Array(pending.keys) { finish(token, .failure(.stopping)) }
    }

    var isEmpty: Bool { renderers.isEmpty }

    /// The connection the next picture goes to: the most recently heard local renderer, else the most recently heard one.
    func chosen() -> UUID? {
        let ordered = renderers.sorted { ($0.value.isLocal ? 1 : 0, $0.value.heard) > ($1.value.isLocal ? 1 : 0, $1.value.heard) }
        return ordered.first?.key
    }

    /// Asks one renderer to draw `tree` with `state` as `request` says; the PNG, or why there is none.
    func picture(of tree: PanelTree, state: [String: JSONValue]?, request: PanelPictureRequest) async -> Result<Data, Problem> {
        guard !stopped else { return .failure(.stopping) }
        guard let connection = chosen(), let renderer = renderers[connection] else { return .failure(.noMac) }
        let token = UUID().uuidString
        let render = PanelRender(
            token: token, tree: tree, state: state, width: request.resolvedWidth, height: request.resolvedHeight,
            appearance: request.resolvedAppearance)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                pending[token] = Pending(connection: connection, continuation: continuation, timer: nil)
                // Cancelled before the continuation was stored: the handler below found nothing to end.
                if Task.isCancelled { finish(token, .failure(.stopping)); return }
                let clock = clock, timeout = timeout
                pending[token]?.timer = Task { [weak self] in
                    guard (try? await clock.sleep(for: timeout)) != nil else { return }
                    await self?.finish(token, .failure(.timedOut))
                }
                Task { [weak self] in
                    do { try await renderer.send(render) } catch { await self?.finish(token, .failure(.unreachable)) }
                }
            }
        } onCancel: {
            Task { await self.finish(token, .failure(.stopping)) }
        }
    }

    /// `panel.render.answer` from `connection`: ends the ask its token names. An unknown or spent token, or one sent to
    /// another connection, is refused (`invalidRequest`) and ends nothing.
    func answer(_ params: PanelRenderAnswerParams, from connection: UUID) throws(ProtocolError) {
        guard pending[params.token]?.connection == connection else {
            throw ProtocolError(code: .invalidRequest, message: "No picture was asked of this connection with that token")
        }
        if let png = params.png {
            let valid = png.count <= PanelRenderAnswerParams.maxPNGBytes && png.starts(with: Self.pngSignature)
            finish(params.token, valid ? .success(png) : .failure(.badPicture))
        } else {
            finish(params.token, .failure(.failed(Self.reason(params.error))))
        }
    }

    private func finish(_ token: String, _ result: Result<Data, Problem>) {
        guard let entry = pending.removeValue(forKey: token) else { return }
        entry.timer?.cancel()
        entry.continuation.resume(returning: result)
    }

    /// A Mac's reason, on one line and capped; none reads "unknown error".
    static func reason(_ text: String?) -> String {
        let line = (text ?? "").unicodeScalars.map { CharacterSet.controlCharacters.contains($0) ? " " : String($0) }.joined()
            .trimmingCharacters(in: .whitespaces)
        guard !line.isEmpty else { return "unknown error" }
        return line.count > maxReasonLength ? String(line.prefix(maxReasonLength)) + "…" : line
    }
}
