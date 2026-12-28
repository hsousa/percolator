import Foundation
import PercolatorProtocol

/// The row of the host setting `browser.sleepTabs` (#1666).
public enum BrowserSleepSetting {
    public static var title: String { String(localized: "Sleep hidden tabs") }
    public static var section: String { String(localized: "Browser") }
    public static var detail: String {
        String(localized: """
        Browser tabs nobody is looking at give their memory back, and load again when you or an agent use them. \
        To keep one tab loaded, turn on Keep Awake in its menu.
        """)
    }
    /// The tab menu's item.
    public static var keepAwakeTitle: String { String(localized: "Keep Awake") }

    /// nil: the host doesn't know the setting (an older daemon, not loaded yet), so its row is hidden.
    public static func isOn(_ host: HostSettings?) -> Bool? { host?.browserSleepTabs }
}
