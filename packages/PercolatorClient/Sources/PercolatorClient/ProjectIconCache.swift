import Foundation
import Observation
import PercolatorProtocol

public extension ProjectSettings {
    /// What the daemon resolved `appearance.icon` to for display (`resolvedIcon`); nil = show the default glyph.
    var effectiveIcon: ResolvedProjectIcon? { resolvedIcon }

    /// The image the daemon found in the repo and shows because nobody set an icon (#902). Only then is an image resolved
    /// without one in the repo's layers: a global icon is never an image.
    internal var detectedIconPath: String? {
        guard self[.icon].layered == nil, case .image(let path, _)? = resolvedIcon else { return nil }
        return path
    }
}

/// Main-actor cache of project icon image bytes, one per host (like `LinkPreviewCache`: owned by the app's host scope,
/// not by `DaemonStore`). One entry per (project, pixel size), keyed by the token the daemon answered with
/// (`result.token`; the file may have changed since the settings named `requested`): a new token replaces it. Also the
/// icon picker's Search previews (`preview(for:path:token:)`), bounded. Bytes are daemon-rendered thumbnails
/// (`project.iconImage(pixels:)`): `tilePixels` for tiles, `previewPixels` for previews.
@MainActor @Observable public final class ProjectIconCache {
    private struct Entry {
        /// The token the caller asked for.
        var requested: String
        /// The token of the bytes the daemon sent.
        var token: String
        var data: Data

        func serves(_ token: String) -> Bool { token == requested || token == self.token }
    }

    /// The sidebar and Settings tiles (≤ 64 pt at 2x).
    nonisolated public static let tilePixels = 128
    /// Search previews (grid tiles ~100 pt wide at 2x; the daemon clamps 192 up to 256).
    nonisolated public static let previewPixels = 256

    private struct TileKey: Hashable {
        var project: QualifiedID<ProjectTag>
        var pixels: Int
    }

    private var loaded: [TileKey: Entry] = [:]
    @ObservationIgnored private var inFlight: [TileKey: (token: String, task: Task<Void, Never>)] = [:]
    @ObservationIgnored private var failed: [TileKey: String] = [:]
    @ObservationIgnored private let fetch: @Sendable (QualifiedID<ProjectTag>, Int) async throws -> ProjectIconImage

    /// A candidate preview: the project, the candidate's repo-relative path, its token (a new token = new bytes) and the
    /// pixel size asked for.
    private struct PreviewKey: Hashable {
        var project: QualifiedID<ProjectTag>
        var path: String
        var token: String
        var pixels: Int
    }

    /// Previews kept (oldest evicted first); refused keys are forgotten all at once past the same count.
    public static let maxPreviews = 64
    private var previews: [PreviewKey: Data] = [:]
    @ObservationIgnored private var previewOrder: [PreviewKey] = []
    @ObservationIgnored private var previewFlights: [PreviewKey: Task<Void, Never>] = [:]
    private var previewRefused: Set<PreviewKey> = []
    /// Transport failures not retried yet (observed: the view shows the failure); `previewRetryReady` = reported once.
    private var previewFailed: Set<PreviewKey> = []
    @ObservationIgnored private var previewRetryReady: Set<PreviewKey> = []
    @ObservationIgnored private let fetchPreview: (@Sendable (QualifiedID<ProjectTag>, String, Int) async throws -> ProjectIconImage)?

    /// `fetch` = the project's resolved icon at a pixel size (`project.iconImage(pixels:)`); `preview` = a candidate's
    /// bytes by path and pixel size (`project.iconImage(path:pixels:)`); nil = previews never load.
    public init(
        fetch: @escaping @Sendable (QualifiedID<ProjectTag>, Int) async throws -> ProjectIconImage,
        preview: (@Sendable (QualifiedID<ProjectTag>, String, Int) async throws -> ProjectIconImage)? = nil
    ) {
        self.fetch = fetch
        fetchPreview = preview
    }

    var previewCount: Int { previews.count }

    /// What a search candidate's preview shows.
    public enum PreviewState: Equatable, Sendable {
        case loading
        case loaded(Data)
        /// The daemon refused the file, or the fetch failed in transport and no retry has started yet.
        case failed
    }

    /// A search candidate's preview bytes, nil until loaded (`previewState(for:path:token:)` without the failure).
    public func preview(for project: QualifiedID<ProjectTag>, path: String, token: String, pixels: Int = previewPixels) -> Data? {
        if case .loaded(let data) = previewState(for: project, path: path, token: token, pixels: pixels) { return data }
        return nil
    }

    /// A search candidate's preview, same sharing and retry rules as `image(for:token:)`, keyed by (project, path,
    /// token, pixels), at most `maxPreviews` kept. A refused key (`ProtocolError`) is `.failed` until its token changes. A
    /// transport failure is `.failed` for the render it causes, then the next render asks again (`.loading`, never a
    /// retry loop: the failure's own re-render only reports it).
    public func previewState(
        for project: QualifiedID<ProjectTag>, path: String, token: String, pixels: Int = previewPixels
    ) -> PreviewState {
        let key = PreviewKey(project: project, path: path, token: token, pixels: pixels)
        if let data = previews[key] { return .loaded(data) }
        guard let fetchPreview else { return .loading }
        if previewRefused.contains(key) { return .failed }
        if previewFlights[key] != nil { return .loading }
        if previewFailed.contains(key), previewRetryReady.insert(key).inserted { return .failed }
        previewRetryReady.remove(key)
        previewFlights[key] = Task { @MainActor in
            previewFailed.remove(key)
            let outcome: Result<ProjectIconImage, any Error>
            do {
                outcome = .success(try await fetchPreview(project, path, pixels))
            } catch {
                outcome = .failure(error)
            }
            previewFlights[key] = nil
            switch outcome {
            case .success(let result):
                previews[key] = result.data
                previewOrder.append(key)
                while previewOrder.count > Self.maxPreviews { previews[previewOrder.removeFirst()] = nil }
            case .failure(let error) where error is ProtocolError:
                if previewRefused.count >= Self.maxPreviews { previewRefused.removeAll() }
                previewRefused.insert(key)
            case .failure:
                if previewFailed.count >= Self.maxPreviews { previewFailed.removeAll() }
                previewFailed.insert(key)
            }
        }
        return .loading
    }

    /// The image bytes for `token` at `pixels`, nil until loaded. The first call per (project, pixels, token) starts one fetch (callers share
    /// it; reading `loaded` registers observation, so views update when it lands). A token the daemon refused
    /// (`ProtocolError`, e.g. `notFound`) is not retried until the token changes; a transport failure (`ClientError`:
    /// closed connection, timeout) is not remembered, so the next call (render) asks again.
    public func image(for project: QualifiedID<ProjectTag>, token: String, pixels: Int = tilePixels) -> Data? {
        let key = TileKey(project: project, pixels: pixels)
        if let entry = loaded[key], entry.serves(token) { return entry.data }
        guard inFlight[key]?.token != token, failed[key] != token else { return nil }
        let task = Task { @MainActor [fetch] in
            let outcome: Result<ProjectIconImage, any Error>
            do {
                outcome = .success(try await fetch(project, pixels))
            } catch {
                outcome = .failure(error)
            }
            guard inFlight[key]?.token == token else { return }
            inFlight[key] = nil
            switch outcome {
            case .success(let result):
                failed[key] = nil
                loaded[key] = Entry(requested: token, token: result.token, data: result.data)
            case .failure(let error) where error is ProtocolError:
                failed[key] = token
            case .failure:
                break
            }
        }
        inFlight[key] = (token, task)
        return nil
    }

    /// Waits for every fetch running now (tests).
    func waitForFetches() async {
        for (_, flight) in inFlight { await flight.task.value }
        for (_, task) in previewFlights { await task.value }
    }
}
