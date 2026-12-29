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

/// The picker of the host setting `browser.memoryLimitGB` (#1675): what the pages may use together before hidden tabs sleep.
public struct BrowserMemoryLimitPicker: Equatable, Sendable {
    public enum Choice: Hashable, Sendable {
        case automatic, gigabytes(Int), noLimit
    }

    public let selection: Choice
    public let choices: [Choice]
    /// What Automatic is on the host, in GB.
    let automatic: Int

    public static var title: String { String(localized: "Memory limit") }
    public static var detail: String {
        String(localized: """
        When pages use more than this together, the hidden tab you looked at longest ago sleeps first. \
        Tabs also sleep when the Mac runs low on memory.
        """)
    }

    /// nil while the host's tabs don't sleep, or when it doesn't know the setting (an older daemon): no row.
    public init?(_ host: HostSettings?) {
        guard let host, host.browserSleepTabs == true, let automatic = host.browserMemoryLimitAutoGB else { return nil }
        self.automatic = automatic
        var sizes: Set = [2, 4, 8, 16]
        switch host.browserMemoryLimitGB {
        case nil: selection = .automatic
        case let limit? where limit > 0:
            selection = .gigabytes(limit)
            sizes.insert(limit) // written by hand
        default: selection = .noLimit
        }
        choices = [.automatic] + sizes.sorted().map(Choice.gigabytes) + [.noLimit]
    }

    public func label(_ choice: Choice) -> String {
        switch choice {
        case .automatic: String(localized: "Automatic (\(automatic) GB)")
        case .gigabytes(let size): String(localized: "\(size) GB")
        case .noLimit: String(localized: "No limit")
        }
    }

    /// What picking `choice` writes.
    public static func value(_ choice: Choice) -> HostSettingValue {
        switch choice {
        case .automatic: .unset
        case .gigabytes(let size): .int(size)
        case .noLimit: .int(0)
        }
    }
}
