#if os(macOS)
import Foundation
import Observation

/// Settings' browsers for the issue extension (#1709, ADR 0076): which are on, what their extension last said, and the app's
/// socket, open only while one is on.
@MainActor @Observable public final class IssueExtensions {
    /// Safari's extension (#1710, ADR 0077): part of the app, and turned on in Safari only.
    public struct Safari: Sendable {
        /// Nil: this build's extension can't reach the app.
        let place: SafariIssueLink.Place?
        let isOn: @MainActor @Sendable () async -> Bool?
        let openSettings: @MainActor @Sendable () async -> String?

        /// `isOn`: what Safari says; nil: it doesn't know the extension. `openSettings`: shows the extension in Safari's settings; why it
        /// couldn't.
        public init(
            place: SafariIssueLink.Place?, isOn: @escaping @MainActor @Sendable () async -> Bool?,
            openSettings: @escaping @MainActor @Sendable () async -> String?
        ) {
            self.place = place
            self.isOn = isOn
            self.openSettings = openSettings
        }
    }

    public enum SafariStatus: Equatable, Sendable {
        case on
        case off
        /// Safari doesn't know the extension (yet), or wasn't asked.
        case unknown
    }

    public enum Status: Equatable, Sendable {
        case connected
        /// It was put together by an older or newer app.
        case outdated
        case seen(Date)
        case notLoaded
    }

    public static let onKey = "issue-extension-browsers"

    public let service: IssueLinkService
    /// The folder the person loads in the browser; nil: this build has none.
    public let extensionFolder: URL?
    /// The installed browsers, and those left on (`refresh()`).
    public private(set) var folders: [BrowserFolder] = []
    /// Ids of the folders that are on.
    public private(set) var on: Set<String>
    /// Why the last switch or the socket failed.
    public private(set) var errorMessage: String?
    public private(set) var safariStatus = SafariStatus.unknown
    /// Why Safari's extension can't reach the app, or its settings didn't open.
    public private(set) var safariError: String?

    @ObservationIgnored private let registration: BrowserRegistration
    @ObservationIgnored private let socket: URL
    @ObservationIgnored private let safari: Safari
    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored private let isInstalled: @MainActor (ChromiumBrowser) -> Bool
    @ObservationIgnored private var hasStarted = false

    /// `defaults`: where the browsers that are on are kept; nil: memory only.
    public init(
        service: IssueLinkService, registration: BrowserRegistration, extensionFolder: URL?, socket: URL, safari: Safari,
        defaults: UserDefaults?,
        isInstalled: @escaping @MainActor (ChromiumBrowser) -> Bool
    ) {
        self.service = service
        self.registration = registration
        self.extensionFolder = extensionFolder
        self.socket = socket
        self.safari = safari
        self.defaults = defaults
        self.isInstalled = isInstalled
        let known = Set(BrowserFolder.grouping(ChromiumBrowser.all).map(\.id))
        on = Set(defaults?.stringArray(forKey: Self.onKey) ?? []).intersection(known)
    }

    /// Once, as the app starts: with every browser off, only Safari's socket opens.
    public func start() {
        guard !hasStarted else { return }
        hasStarted = true
        refresh()
        registration.repair(folders.filter { on.contains($0.id) && $0.browsers.contains(where: isInstalled) })
        follow()
        guard let place = safari.place else { return }
        do { try service.listen(toSafariAt: place) } catch { safariError = error.localizedDescription }
    }

    /// Which browsers are installed, read again.
    public func refresh() {
        let installed = BrowserFolder.grouping(ChromiumBrowser.all.filter(isInstalled))
        let gone = BrowserFolder.grouping(ChromiumBrowser.all).filter { on.contains($0.id) && !installed.map(\.id).contains($0.id) }
        folders = installed + gone
    }

    /// Whether Safari's extension is on, asked again.
    public func refreshSafari() async {
        safariStatus = switch await safari.isOn() {
        case true?: .on
        case false?: .off
        case nil: .unknown
        }
    }

    public func openSafariSettings() async { safariError = await safari.openSettings() }

    public func set(_ folder: BrowserFolder, on isOn: Bool) {
        do {
            if isOn { try registration.turnOn(folder) } else { try registration.turnOff(folder) }
        } catch {
            errorMessage = error.localizedDescription
            return
        }
        errorMessage = nil
        if isOn { on.insert(folder.id) } else { on.remove(folder.id) }
        defaults?.set(on.sorted(), forKey: Self.onKey)
        follow()
    }

    /// The socket and who it answers, as the switches say.
    private func follow() {
        service.allowed = Set(BrowserFolder.grouping(ChromiumBrowser.all).filter { on.contains($0.id) }.flatMap(\.browsers).map(\.id))
        guard !on.isEmpty else { return service.stop() }
        do { try service.listen(socket: socket, helper: registration.helper) } catch { errorMessage = error.localizedDescription }
    }

    public func status(of folder: BrowserFolder) -> Status {
        let ids = folder.browsers.map(\.id)
        let connected = ids.filter(service.connected.contains)
        let seen = (connected.isEmpty ? ids : connected).compactMap { service.seen[$0] }
        guard let last = seen.max(by: { $0.at < $1.at }) else { return .notLoaded }
        if service.isOutdated(last.version) { return .outdated }
        return connected.isEmpty ? .seen(last.at) : .connected
    }
}
#endif
