import Foundation
import PercolatorProtocol

/// The row of the host setting `browser.issueSection` (#1707).
public enum BrowserIssueSectionSetting {
    public static var title: String { String(localized: "Show sessions in issue pages") }
    public static var detail: String {
        String(localized: """
        A GitHub issue you open in a browser tab shows its session, with a button that takes you to it, or one that starts a \
        session. The page can read what is shown there.
        """)
    }

    /// nil: the host doesn't know the setting (an older daemon, not loaded yet), so its row is hidden.
    public static func isOn(_ host: HostSettings?) -> Bool? { host?.browserIssueSection }
}
