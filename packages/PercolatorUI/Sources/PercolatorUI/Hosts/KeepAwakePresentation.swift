import Foundation
import PercolatorProtocol

/// A host's `host.keepAwake` (#714) as both apps show it (Mac Settings > Agents, the iOS host page): words and state.
/// Pure.
public enum KeepAwakePresentation {
    public static func title(locale: Locale = .current) -> String {
        String(localized: "Stay awake while agents work", bundle: #bundle, locale: locale)
    }

    public static func detail(locale: Locale = .current) -> String {
        String(
            localized: """
                The host doesn't go to sleep while an agent runs a turn, a background task or a build, nor for a minute \
                after, so work you started from elsewhere finishes. An agent waiting for you doesn't count. The display \
                still sleeps, and closing a laptop's lid still puts it to sleep.
                """,
            bundle: #bundle, locale: locale)
    }

    /// The toggle's state: the published value, else on (the daemon's default).
    public static func isOn(_ settings: HostSettings?) -> Bool { settings?.keepAwake ?? true }

    /// Whether to offer the toggle: a daemon before protocol 200 publishes no `keepAwake` and refuses the key.
    public static func isOffered(_ settings: HostSettings?) -> Bool { settings?.keepAwake != nil }
}
