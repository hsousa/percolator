import Foundation
import Observation
import PercolatorProtocol

/// One remote image of a panel tab (ADR 0071), by address: what its views draw, kept across the tab's refreshes. Its own
/// observable, so an image that arrives redraws only the views showing it.
@MainActor @Observable
public final class PanelImageEntry {
    enum Load: Equatable {
        case idle
        /// Needed, behind `maxImageLoads` others.
        case queued
        /// Asked, by `ask`: only its answer applies.
        case loading(ask: Int)
        /// The link dropped while asked, or the panel hadn't run yet: asked again on the next link or view.
        case waiting
        case loaded(Data)
        case failed(String?)
        case refused(String?)
        /// The daemon didn't know the host as allowed: until the panel's hosts change.
        case denied
    }

    public let id = UUID()
    public let url: URL
    /// The host the image is allowed by; nil: an address that can't be asked for.
    public let host: String?
    fileprivate(set) var load: Load = .idle {
        didSet { if case .loaded = load { generation += 1 } }
    }
    /// +1 per picture that arrived: what is drawn from its data is kept by this.
    public private(set) var generation = 0
    /// The picture's pixel size once drawn: its room is kept when its data was dropped.
    public var pixelSize: CGSize?
    @ObservationIgnored fileprivate var visible: Set<UUID> = []
    @ObservationIgnored fileprivate var lastUse = 0

    init(url: URL) {
        self.url = url
        host = PanelImageAddress.host(of: url)
    }

    fileprivate var bytes: Int { if case .loaded(let data) = load { data.count } else { 0 } }
}

/// Remote images of a detail's Markdown (#1663, ADR 0071). The daemon fetches them, from hosts the person allowed for this
/// panel; an image is asked for once a view shows it, and its data dropped when many others were shown since.
extension PanelTabModel {
    /// What an image's place shows.
    public enum ShownImage: Equatable, Sendable {
        /// Its host waits for the person.
        case notAllowed(host: String)
        case loading
        case loaded(Data)
        case failed(String?)
        /// It breaks a rule: nothing the person does here loads it.
        case refused(String?)
    }

    /// The most image data kept; what is on screen stays whatever it weighs.
    public static let maxImageBytes = 48 * 1024 * 1024

    /// Requests at once: as many as the daemon fetches. More would only wait there, in its connection's slots for requests.
    static let maxImageLoads = 4

    /// Whether the tab's daemon loads images; an older one: they stay links.
    public var showsImages: Bool { imageHosts != nil }

    public func imageEntry(_ url: URL) -> PanelImageEntry {
        if let entry = images[url] { return entry }
        let entry = PanelImageEntry(url: url)
        images[url] = entry
        return entry
    }

    public func shownImage(_ entry: PanelImageEntry) -> ShownImage {
        guard let host = entry.host, entry.url.absoluteString.utf8.count <= PanelImageParams.maxURLBytes else { return .refused(nil) }
        guard imageHosts?.contains(host) == true, entry.load != .denied else { return .notAllowed(host: host) }
        return switch entry.load {
        case .idle, .queued, .loading, .waiting, .denied: .loading
        case .loaded(let data): .loaded(data)
        case .failed(let message): .failed(message)
        case .refused(let message): .refused(message)
        }
    }

    /// Whether showing the image asks for it.
    public func imageNeedsLoad(_ entry: PanelImageEntry) -> Bool { entry.load == .idle && shownImage(entry) == .loading }

    /// `view` shows the image, or stopped to. One that needs its data asks for it.
    public func setImage(_ entry: PanelImageEntry, visible: Bool, in view: UUID) {
        guard visible else {
            entry.visible.remove(view)
            // Scrolled past before its turn.
            if entry.visible.isEmpty, entry.load == .queued { entry.load = .idle }
            return
        }
        entry.visible.insert(view)
        imageUses += 1
        entry.lastUse = imageUses
        if imageNeedsLoad(entry) { loadImage(entry) }
    }

    /// Try Again on a failed image.
    public func retryImage(_ entry: PanelImageEntry) {
        guard case .failed = entry.load else { return }
        entry.load = .idle
        if imageNeedsLoad(entry) { loadImage(entry) }
    }

    /// The image's data couldn't be drawn.
    public func imageUndrawable(_ entry: PanelImageEntry) {
        if case .loaded = entry.load { entry.load = .failed(nil) }
    }

    public func isAllowingImageHost(_ host: String) -> Bool { allowingImageHosts.contains(host) }

    /// Always Load from Host, on any of its images: the panel's hosts come back with a view.
    public func allowImageHost(_ host: String) {
        guard allowingImageHosts.insert(host).inserted else { return }
        Task { [weak self, source, key] in
            var failure: (any Error)?
            do { try await source.setPanelImageHost(session: key.session, tab: key.tab, host: host, allowed: true) } catch { failure = error }
            guard let self else { return }
            self.allowingImageHosts.remove(host)
            if let failure { self.actionError = Self.message(failure) }
        }
    }

    private func loadImage(_ entry: PanelImageEntry) {
        guard imageLoads < Self.maxImageLoads else {
            entry.load = .queued
            return
        }
        imageLoads += 1
        imageAsks += 1
        let ask = imageAsks
        entry.load = .loading(ask: ask)
        let link = source.linkGeneration
        let settles = viewSettles
        Task { [weak self, source, key] in
            let load: PanelImageEntry.Load
            do {
                load = Self.load(try await source.panelImage(session: key.session, tab: key.tab, url: entry.url.absoluteString))
            } catch ClientError.connectionClosed {
                load = .waiting
            } catch let error as ProtocolError where error.code == .panelActionGone {
                // A daemon that restarted has no tree until the panel ran.
                load = .waiting
            } catch {
                load = .failed(Self.message(error))
            }
            guard let self else { return }
            self.imageLoads -= 1
            defer { self.loadQueuedImages() }
            // A host taken back meanwhile: its answer isn't kept.
            guard entry.load == .loading(ask: ask) else { return }
            entry.load = load
            if load == .waiting, self.source.linkGeneration != link || self.viewSettles != settles { self.restart(entry) }
            self.dropUnseenImages()
        }
    }

    private func loadQueuedImages() {
        for entry in images.values.filter({ $0.load == .queued }).sorted(by: { $0.lastUse < $1.lastUse }) {
            guard imageLoads < Self.maxImageLoads else { return }
            loadImage(entry)
        }
    }

    private static func load(_ image: PanelImage) -> PanelImageEntry.Load {
        switch image.state {
        case .loaded: image.data.map { .loaded($0) } ?? .failed(nil)
        case .notAllowed: .denied
        case .refused: .refused(image.message)
        case .failed: .failed(image.message)
        }
    }

    /// A new link, or a run's view: images refused for want of one are asked for again.
    func retryWaitingImages() {
        for entry in images.values where entry.load == .waiting { restart(entry) }
    }

    /// The panel's hosts changed: a host taken back keeps nothing, one just allowed is asked.
    func imageHostsChanged() {
        for entry in images.values {
            guard let host = entry.host else { continue }
            if imageHosts?.contains(host) != true {
                entry.load = .idle
                entry.pixelSize = nil
            } else if entry.load == .denied || entry.load == .idle {
                restart(entry)
            }
        }
    }

    private func restart(_ entry: PanelImageEntry) {
        entry.load = .idle
        if !entry.visible.isEmpty, imageNeedsLoad(entry) { loadImage(entry) }
    }

    /// Past `maxImageBytes`, the data shown longest ago goes; an image back on screen is asked for again (the daemon
    /// keeps it too).
    private func dropUnseenImages() {
        var total = images.values.reduce(0) { $0 + $1.bytes }
        guard total > Self.maxImageBytes else { return }
        for entry in images.values.filter({ $0.visible.isEmpty && $0.bytes > 0 }).sorted(by: { $0.lastUse < $1.lastUse }) {
            total -= entry.bytes
            entry.load = .idle
            if total <= Self.maxImageBytes { return }
        }
    }
}
