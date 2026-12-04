import Foundation
import Observation
import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// The host chip of a remote host's browser tab (#259): the connection's current name; nothing for This Mac.
public enum BrowserHostChip {
    public static func label(ref: HostRef, name: String) -> String? {
        guard case .remote(let id) = ref else { return nil }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? id : trimmed
    }
}

/// The URL of a daemon-toolbar tab (#323 local host, #317 remote media, #444 iOS), as the daemon keeps it.
public enum BrowserDaemonTabURL {
    /// The tab's URL; nil when blank or unparseable.
    public static func page(_ tab: BrowserTab?) -> URL? {
        guard let tab, !tab.url.isEmpty else { return nil }
        return URL(string: tab.url)
    }

    /// Nothing loaded: no URL or `about:blank`.
    public static func isBlank(_ url: String?) -> Bool {
        guard let url, !url.isEmpty else { return true }
        return url == "about:blank"
    }

    /// The empty state (dev servers, New Tab) shows over a tab that exists and has nothing loaded, unless the page
    /// overlay is showing a failure (unavailable, crashed, ended): that explanation wins over the dev servers.
    public static func showsEmptyState(_ tab: BrowserTab?, overlayShowsFailure: Bool = false) -> Bool {
        guard let tab, !overlayShowsFailure else { return false }
        return isBlank(tab.url)
    }

    /// A blank tab asks for the address field's focus (a new tab: type straight away).
    public static func shouldFocusAddress(_ tab: BrowserTab?) -> Bool { isBlank(tab?.url) }

    /// What Open in Default Browser hands THIS device: a web URL, except a remote host's loopback one (that is the
    /// host's localhost; this device's browser would load its own port): nil.
    public static func external(_ tab: BrowserTab?, isRemote: Bool) -> URL? {
        guard let url = page(tab), BrowserURL.isWeb(url.absoluteString) else { return nil }
        return isRemote && BrowserURL.isLoopback(url.absoluteString) ? nil : url
    }
}

/// The daemon toolbar's address field (#1230): what it shows as the tab's URL changes. Focus alone isn't typing: the
/// field follows the tab unless the person edited it while focused (then the typed text stays, as Safari/Chrome), and
/// their own back/forward/reload discards the edit.
public struct BrowserAddressField: Equatable {
    /// What the field shows (the text field's binding).
    public var text: String
    /// The text the toolbar last put there (tab URL, submitted address): `text` differing = the person's edit.
    public private(set) var shown: String
    /// The text field's selection binding (nil until the field reports one).
    public var selection: TextSelection?
    /// A local path submitted, until the tab reports its `file://` URL (#931).
    public private(set) var awaitsFileURL = false

    public init(url: String? = nil) {
        text = url ?? ""
        shown = text
    }

    public var isEdited: Bool { text != shown }

    /// The tab's URL changed; true when the field now shows it.
    @discardableResult
    public mutating func follow(_ url: String?, focused: Bool) -> Bool {
        let url = url ?? ""
        let resolvesPath = awaitsFileURL && url.lowercased().hasPrefix("file:")
        if resolvesPath { awaitsFileURL = false }
        // Focused: an edit holds off any URL, a path awaiting its file URL every other one.
        if focused && (isEdited || (awaitsFileURL && !resolvesPath)) { return false }
        show(url)
        return true
    }

    /// The person's own back/forward/reload: their edit (or a path awaiting its URL) goes, the field shows the tab's
    /// `url`.
    public mutating func discardEdit(url: String?) {
        awaitsFileURL = false
        show(url ?? "")
    }

    /// The field lost focus: what it holds no longer counts as an edit, nor holds off the tab (a path never resolved).
    public mutating func focusLost() {
        shown = text
        awaitsFileURL = false
    }

    /// The address submitted (normalized web URL, or a local path the daemon resolves).
    public mutating func submitted(_ address: String, isPath: Bool) {
        awaitsFileURL = isPath
        show(address)
    }

    /// `range` covers all of a non-empty `text`.
    public static func selectsAll(_ range: Range<String.Index>?, of text: String) -> Bool {
        !text.isEmpty && range == text.startIndex..<text.endIndex
    }

    /// `selection` covers all of `text` (a single range).
    public static func selectsAll(_ selection: TextSelection?, of text: String) -> Bool {
        guard case .selection(let range)? = selection?.indices else { return false }
        return selectsAll(range, of: text)
    }

    /// Every replacement of the text moves the selection off the old text's (stale) indices: all of it stays all of the
    /// new text, anything else becomes a caret at its end.
    private mutating func show(_ value: String) {
        let wasAll = Self.selectsAll(selection, of: text)
        text = value
        shown = value
        guard selection != nil else { return }
        selection = wasAll ? TextSelection(range: text.startIndex..<text.endIndex) : TextSelection(insertionPoint: text.endIndex)
    }
}

/// Dev-server following (#257, #320): the session's `PortsSession` is leased only while the empty state or the Dev
/// servers popover shows (the daemon polls `lsof` only while someone follows).
public enum BrowserPortsFollow {
    /// Pure: followed while the tab is empty or the popover is open.
    public static func shouldFollow(isEmpty: Bool, popoverShown: Bool) -> Bool { isEmpty || popoverShown }

    /// Takes or gives back `lease`; idempotent (never a second lease, never a double release).
    @MainActor
    public static func update<S>(_ lease: inout SessionLease<S>?, follows: Bool, acquire: () -> SessionLease<S>) {
        if follows {
            if lease == nil { lease = acquire() }
        } else {
            release(&lease)
        }
    }

    /// Gives `lease` back, once.
    @MainActor
    public static func release<S>(_ lease: inout SessionLease<S>?) {
        guard let held = lease else { return }
        lease = nil
        held.release()
    }
}

/// Clear Cookies and Storage for the tab's site (#320): the target, wording and enablement. Pure
/// (`BrowserSiteClearTests`).
public enum BrowserSiteClear {
    /// What clearing the tab targets (`PublicSuffix.approvalSite`: the site, or a private host's own name, `localhost`
    /// for its aliases); nil for no URL, a non-web URL, or an IPv6 literal (the host rejects it).
    public static func site(of tab: BrowserTab?) -> String? {
        guard let tab, let literal = PublicSuffix.site(forURL: tab.url), canClear(literal),
              let site = PublicSuffix.approvalSite(forURL: tab.url) else { return nil }
        return site
    }

    /// The host clears any site but an IPv6 literal.
    public static func canClear(_ site: String) -> Bool { !site.contains(":") }

    /// No writes while the host reconnects (the Settings host panes' rule).
    public static func isHostReadOnly(_ connection: DaemonStore.Connection) -> Bool {
        if case .reconnecting = connection { true } else { false }
    }

    public static func isEnabled(site: String?, hostReadOnly: Bool, isClearing: Bool, hasProject: Bool) -> Bool {
        site != nil && !hostReadOnly && !isClearing && hasProject
    }

    public static func menuTitle(site: String?) -> String {
        String(localized: "Clear Cookies and Storage for \(site ?? "This Site")…", bundle: #bundle)
    }

    public static func dialogTitle(site: String) -> String {
        String(localized: "Clear cookies and storage for \(site)?", bundle: #bundle)
    }

    public static func dialogMessage(site: String) -> String {
        String(localized: """
            Removes cookies and storage for \(site) from the shared browser profile. This applies to every project's tabs, \
            not just this one. Other sites are not touched.
            """, bundle: #bundle)
    }

    public static let confirmTitle = String(localized: "Clear cookies and storage", bundle: #bundle)

    public static func clearedNotice(site: String) -> String {
        String(localized: "Cookies and storage cleared for \(site).", bundle: #bundle)
    }
}

/// The result of one clear, shown inline under the toolbar until dismissed or the next clear.
@MainActor @Observable
public final class BrowserSiteClearModel {
    public enum Notice: Equatable {
        case cleared(site: String)
        case failed(String)
    }

    public private(set) var isClearing = false
    public private(set) var notice: Notice?

    public init() {}

    public func clear(site: String, using action: @MainActor () async throws -> Void) async {
        guard !isClearing else { return }
        isClearing = true
        notice = nil
        defer { isClearing = false }
        do {
            try await action()
            notice = .cleared(site: site)
        } catch {
            notice = .failed(ErrorMessage.text(for: error))
        }
    }

    public func dismissNotice() { notice = nil }
}

/// The ⋯ menu's Appearance choice (#263, #320): what the person picks for a tab's page `prefers-color-scheme`. Maps to
/// the daemon's stored `BrowserTab.appearance` (nil = follow the system, which the daemon applies to the page).
public enum BrowserAppearanceChoice: String, CaseIterable, Identifiable, Sendable {
    case system
    case light
    case dark

    public var id: String { rawValue }

    /// The choice a tab's stored override shows as (nil = System).
    public init(_ stored: BrowserAppearance?) {
        switch stored {
        case nil: self = .system
        case .light?: self = .light
        case .dark?: self = .dark
        }
    }

    /// What `browser.setAppearance` carries: nil clears the override.
    public var stored: BrowserAppearance? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }

    public var label: String {
        switch self {
        case .system: String(localized: "System", bundle: #bundle)
        case .light: String(localized: "Light", bundle: #bundle)
        case .dark: String(localized: "Dark", bundle: #bundle)
        }
    }

    /// The ⋯ menu item's accessibility identifier.
    public var accessibilityIdentifier: String { "browser-menu-appearance-\(rawValue)" }
}

/// A step through the tab's history (#374): toolbar buttons, a mouse's back/forward button.
public enum BrowserHistoryStep: Sendable, Equatable {
    case back, forward

    /// The tab has history that way (= the toolbar button is enabled); no tab = no.
    public func isPossible(in tab: BrowserTab?) -> Bool {
        switch self {
        case .back: tab?.canGoBack == true
        case .forward: tab?.canGoForward == true
        }
    }
}
