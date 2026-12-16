import Foundation

/// How a panel tab refreshes while no client shows it (ADR 0050, #1418). The manifest's `refresh.hidden` sets a panel's
/// default; the host setting `panels.refresh.<name>` (`HostSettings.panelRefresh`) overrides it. Added in 204.
public enum PanelRefreshMode: String, Codable, Hashable, Sendable, CaseIterable {
    /// A hidden tab's gap doubles from the base interval up to 30 min; its session events only mark it stale.
    case backoff
    /// A hidden tab refreshes like a shown one.
    case always
    /// No timer, watched file or session event reruns the tab; opening, toolbar changes and panel edits still do.
    case paused
}
