import Foundation
import Observation
import PercolatorProtocol
import PercolatorUI

/// Settings > Browser sites for one host (#321): the picked project's site grants, with revoke and clear-data actions.
/// Every request goes through injected closures (`DaemonStore.browserSiteGrants`/`revokeBrowserSite`/`clearBrowserSiteData`).
/// An answer for a project that is no longer shown is dropped (`loadID`).
@MainActor @Observable
final class BrowserSitesPaneModel {
    enum Phase: Equatable {
        case loading
        case loaded
        case failed(String)
    }

    /// A project's clear-data outcome for one site, shown inline on its row.
    enum ClearOutcome: Equatable {
        case cleared
        case failed(String)
    }

    struct ProjectChoice: Identifiable, Hashable {
        let name: String
        /// Canonical path, the grants' key.
        let path: String
        var id: String { path }
    }

    private(set) var projects: [ProjectChoice] = []
    private(set) var selected: String?
    private(set) var grants: [BrowserSiteGrant] = []
    private(set) var phase: Phase = .loading
    /// Sites with a revoke or clear under way.
    private(set) var busy: Set<String> = []
    private(set) var clearOutcomes: [String: ClearOutcome] = [:]
    /// A refused revoke, for the pane's alert.
    var errorMessage: String?

    /// False once the host said decisions can't be saved (`BrowserSiteGrantList.persisted == false`); kept through a failed reload.
    private(set) var persisted = true
    /// A clear is under way (the host answers a second one `busy`).
    private(set) var isClearing = false

    var showsUnsavedNotice: Bool { !persisted }

    @ObservationIgnored private let load: @MainActor (String) async throws -> BrowserSiteGrantList
    @ObservationIgnored private let revokeAction: @MainActor (String, String) async throws -> Void
    @ObservationIgnored private let clearAction: @MainActor (String, String) async throws -> Void
    @ObservationIgnored private var loadID = 0

    init(
        remembered: String?,
        load: @escaping @MainActor (String) async throws -> BrowserSiteGrantList,
        revoke: @escaping @MainActor (String, String) async throws -> Void,
        clear: @escaping @MainActor (String, String) async throws -> Void
    ) {
        selected = remembered
        self.load = load
        revokeAction = revoke
        clearAction = clear
    }

    static let consentLine = String(localized: """
        Approval is consent for the agent to act on a site, not a limit on what it can see. Page content given to the \
        agent is untrusted.
        """)

    /// The host's `browser.publicSites` (#962) as published, else the default.
    static func publicSites(_ settings: HostSettings?) -> BrowserPublicSites { settings?.browserPublicSites ?? .allow }

    static let publicSitesFooter = String(localized: """
        Allow lets agents use any public website without asking, inside your logged-in browser profile. Blocked sites stay \
        blocked. Local and private-network addresses, and programs that aren't your agent, always ask.
        """)

    static func emptyText(_ mode: BrowserPublicSites) -> String {
        switch mode {
        case .ask: String(localized: "No sites yet. The agent asks the first time it uses one.")
        case .allow: String(localized: "No saved sites. The agent asks the first time it uses a private one.")
        }
    }

    static func revokeHelp(_ mode: BrowserPublicSites) -> String {
        switch mode {
        case .ask: String(localized: "Forget this decision; the agent asks again next time.")
        case .allow: String(localized: "Forget this decision; the agent may use a public site again without asking, and asks for a private one.")
        }
    }

    static let unsavedNotice = String(localized: """
        Decisions can't be saved right now (the grants file is unreadable or from a newer version). They apply until \
        Percolator restarts.
        """)

    /// The clear is browser-profile-wide (the daemon ignores the project), so the text says so.
    static func clearHelp(for site: String) -> String {
        String(localized: "Clears cookies and storage for \(site) in the shared browser profile, for every project. Other sites are not touched.")
    }

    /// The host rejects IPv6 literals in `site.clear`; dotted IPv4 and names are fine.
    nonisolated static func canClear(_ site: String) -> Bool { BrowserSiteClear.canClear(site) }

    static let clearTitle = String(localized: "Clear cookies and storage")

    /// The host's projects changed: the selection stays while its project exists, else the first project; nothing
    /// reloads unless the selection moved.
    func update(projects choices: [ProjectChoice]) {
        projects = choices
        let keep = selected.flatMap { path in choices.contains { $0.path == path } ? path : nil }
        let next = keep ?? choices.first?.path
        if next != selected { select(next) }
        if next == nil { phase = .loaded }
    }

    func select(_ path: String?) {
        guard path != selected else { return }
        selected = path
        grants = []
        clearOutcomes = [:]
        busy = []
        phase = path == nil ? .loaded : .loading
        loadID += 1
    }

    /// Loads the selected project's grants (the pane's task; again on reconnect and after an answered approval).
    func reload() async {
        guard let path = selected else { return }
        loadID += 1
        let id = loadID
        do {
            let list = try await load(path)
            guard id == loadID, path == selected else { return }
            persisted = list.persisted != false
            grants = list.grants.sorted { $0.site < $1.site }
            phase = .loaded
        } catch is CancellationError {
            return
        } catch {
            guard id == loadID, path == selected else { return }
            if case .loaded = phase, !grants.isEmpty { return }  // keep what shows through a blip
            phase = .failed(ErrorMessage.text(for: error))
        }
    }

    /// Drops the grant at once; a refusal puts the list back to what the host holds.
    func revoke(_ site: String) async {
        guard let path = selected, !busy.contains(site) else { return }
        busy.insert(site)
        let before = grants
        grants.removeAll { $0.site == site }
        defer { busy.remove(site) }
        do {
            try await revokeAction(path, site)
        } catch {
            if path == selected { grants = before }
            errorMessage = ErrorMessage.text(for: error)
        }
        if path == selected { await reload() }
    }

    func clearData(_ site: String) async {
        guard let path = selected, !busy.contains(site), !isClearing, Self.canClear(site) else { return }
        busy.insert(site)
        isClearing = true
        clearOutcomes[site] = nil
        defer {
            busy.remove(site)
            isClearing = false
        }
        do {
            try await clearAction(path, site)
            if path == selected { clearOutcomes[site] = .cleared }
        } catch {
            if path == selected { clearOutcomes[site] = .failed(ErrorMessage.text(for: error)) }
        }
    }

    static func decisionText(_ decision: BrowserSiteDecision) -> String {
        switch decision {
        case .allow: String(localized: "Allowed")
        case .deny: String(localized: "Blocked")
        }
    }
}
