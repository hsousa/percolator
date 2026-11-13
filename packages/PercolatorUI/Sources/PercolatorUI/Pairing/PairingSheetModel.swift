import Foundation
import Observation
import PercolatorClient
import PercolatorProtocol

/// The iOS pairing sheet's rules (#433), pure so they are tested without views: scan a code (or paste a link, or open a
/// `percolator(-dev)://pair` URL) → confirm what the link says (host, key, expiry, routes and whether each answers,
/// this device's name) → pair through `HostPairing` (no code: the key comes from the link).
@MainActor @Observable
public final class PairingSheetModel: Identifiable {
    public enum Screen: Equatable, Sendable {
        case scan
        case paste
        case confirm(InvitationPreview)
        case pairing
        case unreachable(String)
        case failed(String)
        case connected
    }

    public enum Reachability: Equatable, Sendable {
        /// `notChecked`: an address anyone could answer, never probed before Pair (`RouteKind.probesUnasked`, #532).
        case checking, reachable, unreachable, notChecked
    }

    public struct Route: Equatable, Identifiable, Sendable {
        public let url: URL
        public let kind: RouteKind
        /// "studio.local:7420".
        public let address: String
        public var reachability: Reachability
        public var id: URL { url }
    }

    public enum Message {
        public static let notAPairingCode = String(localized: "Not a Percolator pairing code.", bundle: #bundle)
    }

    public let pairing: HostPairing
    /// Link mode's text (the Paste step), parsed once per change.
    public var pasteText = "" {
        didSet { pasteInput = InvitationLinkInput.evaluate(pasteText, now: now(), scheme: scheme) }
    }
    public private(set) var pasteInput: InvitationLinkInput = .empty
    /// Why the last scanned code can't be used (nil once a good one is scanned).
    public private(set) var scanMessage: String?
    /// The name the host lists this device under (saved on Pair, used for every later pairing).
    public var deviceName: String
    public private(set) var routes: [Route] = []
    /// The clock the link's (advisory) expiry is checked against; tests replace it.
    @ObservationIgnored public var now: @Sendable () -> Date = Date.init

    private var step: Step = .scan
    @ObservationIgnored private let hosts: HostsStore
    @ObservationIgnored private let scheme: String
    @ObservationIgnored private let probe: RouteProbe
    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private let saveDeviceName: (String) -> Void
    /// The code just left (Back, Scan Again): the camera still sees it, so it is ignored until another code is read.
    @ObservationIgnored private var leftCode: String?
    /// The text the confirmed link came from (what the camera reads again).
    @ObservationIgnored private var confirmedCode: String?

    private enum Step: Equatable {
        case scan, paste
        case confirm(InvitationPreview)
    }

    /// - Parameters:
    ///   - scheme: this flavor's pairing scheme; a link for the other build is refused.
    ///   - device: how this device is named in messages ("iPhone", "iPad"), and its name until one is chosen.
    ///   - clock: paces `watchRoutes`.
    ///   - saveDeviceName: keeps the chosen name for the next launch.
    public init(
        hosts: HostsStore, scheme: String, device: String, probe: RouteProbe = RouteProbe(),
        clock: any Clock<Duration> = ContinuousClock(), saveDeviceName: @escaping (String) -> Void
    ) {
        self.hosts = hosts
        self.scheme = scheme
        self.probe = probe
        self.clock = clock
        self.saveDeviceName = saveDeviceName
        pairing = HostPairing(device: device)
        deviceName = hosts.deviceName ?? device
    }

    public var screen: Screen {
        switch pairing.phase {
        case .connecting, .awaiting: return .pairing
        case .unreachable(let message): return .unreachable(message)
        case .failed(let message): return .failed(message)
        case .connected: return .connected
        case .idle: break
        }
        switch step {
        case .scan: return .scan
        case .paste: return .paste
        case .confirm(let preview): return .confirm(preview)
        }
    }

    /// The registered host the confirmed link is for, if any: pairing re-invites it under its own name.
    public var knownHostName: String? {
        guard case .confirm(let preview) = step else { return nil }
        return HostPairing.knownHost(for: preview.link, hosts: hosts)?.name
    }

    public var canContinue: Bool { pasteInput.preview != nil }

    public var canPair: Bool {
        guard case .confirm = screen else { return false }
        return !DeviceName.cleaned(deviceName).isEmpty
    }

    /// A code the scanner read: a usable link confirms, anything else stays scanning and says why.
    public func scanned(_ text: String) {
        guard isChoosing else { return }
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text != leftCode else { return }
        leftCode = nil
        switch InvitationLinkInput.evaluate(text, now: now(), scheme: scheme) {
        case .valid(let preview):
            scanMessage = nil
            confirm(preview, from: text)
        case .invalid(let message):
            // Any QR code reaches the scanner: one that isn't a pairing link at all reads plainly.
            let isLink = (try? PairingLink.parse(text)) != nil || PairingLink.schemes.contains { text.lowercased().hasPrefix("\($0)://") }
            scanMessage = isLink ? message : Message.notAPairingCode
        case .empty:
            break
        }
    }

    /// A URL opened with the app: confirms a usable link, else shows it in Paste with why. Replaces a failure shown;
    /// ignored while pairing.
    public func open(url text: String) {
        pairing.clearFailure()
        guard isChoosing else { return }
        pasteText = text
        if let preview = pasteInput.preview { confirm(preview, from: pasteText) } else { step = .paste }
    }

    public func showPaste() {
        guard isChoosing else { return }
        step = .paste
    }

    public func continueFromPaste() {
        guard let preview = pasteInput.preview else { return }
        confirm(preview, from: pasteText)
    }

    /// Back to scanning (from Paste or Confirm).
    public func back() {
        guard isChoosing else { return }
        leaveConfirm()
        step = .scan
        routes = []
    }

    /// After a failure: scan again, the pairing forgotten.
    public func scanAgain() {
        pairing.clearFailure()
        leaveConfirm()
        step = .scan
        routes = []
        scanMessage = nil
    }

    /// Probes the confirmed link's private routes (never a `notChecked` one); an answer for a link no longer shown is
    /// dropped.
    public func checkRoutes() async {
        guard case .confirm(let preview) = step else { return }
        let urls = routes.map(\.url)
        let probed = routes.indices.filter { routes[$0].reachability != .notChecked }
        guard !probed.isEmpty else { return }
        let answers = await probe.reachable(probed.map { urls[$0] })
        guard case .confirm(let current) = step, current == preview, routes.map(\.url) == urls else { return }
        for (index, answer) in zip(probed, answers) {
            routes[index].reachability = answer ? .reachable : .unreachable
        }
    }

    /// `checkRoutes` now and then every `interval` until every probed route answered (the first try may race the Local
    /// Network prompt, or the person joins the network meanwhile). Ends when cancelled (the confirm screen goes).
    public func watchRoutes(every interval: Duration) async {
        while !Task.isCancelled {
            await checkRoutes()
            guard routes.contains(where: { $0.reachability == .unreachable || $0.reachability == .checking }) else { return }
            do { try await clock.sleep(for: interval) } catch { return }
        }
    }

    /// Saves this device's name and pairs from the confirmed link.
    public func pair() {
        guard canPair, case .confirm(let preview) = step else { return }
        let name = DeviceName.sanitized(deviceName)
        deviceName = name
        hosts.deviceName = name
        saveDeviceName(name)
        let hostName: String? = HostPairing.knownHost(for: preview.link, hosts: hosts) == nil
            ? Self.uniqueName(preview.defaultName, existing: hosts.remotes.map(\.name))
            : nil
        do {
            try pairing.add(link: preview.link, name: hostName, hosts: hosts)
        } catch {
            scanMessage = ErrorMessage.text(for: error)
            step = .scan
        }
    }

    public func retry() async {
        await pairing.retry(hosts: hosts)
    }

    /// Closed or cancelled: a host still pairing is removed (a connected one stays).
    public func cancel() async {
        await pairing.cancel(hosts: hosts)
    }

    /// `base`, or `base 2`, `base 3`… so no two hosts share a name (case-insensitive); "Host" for an empty base.
    public static func uniqueName(_ base: String, existing: [String]) -> String {
        let base = base.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? String(localized: "Host", bundle: #bundle) : base
        let taken = Set(existing.map { $0.lowercased() })
        guard taken.contains(base.lowercased()) else { return base }
        var number = 2
        while taken.contains("\(base) \(number)".lowercased()) { number += 1 }
        return "\(base) \(number)"
    }

    // MARK: Private

    /// Scanning, pasting or confirming (nothing under way, no failure shown).
    private var isChoosing: Bool { pairing.phase == .idle }

    private func leaveConfirm() {
        if case .confirm = step { leftCode = confirmedCode }
    }

    private func confirm(_ preview: InvitationPreview, from code: String) {
        confirmedCode = code.trimmingCharacters(in: .whitespacesAndNewlines)
        step = .confirm(preview)
        routes = preview.routes.map {
            Route(
                url: $0, kind: RouteKind(url: $0), address: InvitationPreview.routeLabel($0),
                reachability: RouteKind.probesUnasked($0) ? .checking : .notChecked
            )
        }
    }
}
