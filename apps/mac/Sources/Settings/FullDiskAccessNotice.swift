import Foundation

/// What a host without Full Disk Access shows: why it matters and how to grant it. Pure.
struct FullDiskAccessNotice: Equatable {
    let title: String
    let steps: String
    let rowWarning: String

    static let titleText = String(localized: "Percolator can't read protected folders")
    /// Settings > Remote's pointer row (#964): why it matters when the person isn't at this Mac.
    static let remoteReason = String(localized: "Remote devices can't answer macOS access prompts for Desktop, Documents or Downloads.")

    static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")! // swiftlint:disable:this force_unwrapping

    /// This Mac's app name (`CFBundleDisplayName` ?? `CFBundleName` ?? "Percolator").
    static var thisAppName: String {
        let info = Bundle.main.infoDictionary
        return (info?["CFBundleDisplayName"] as? String) ?? (info?["CFBundleName"] as? String) ?? "Percolator"
    }

    /// nil unless the daemon reported `false` while connected (nil = unknown/older daemon: say nothing).
    static func make(fullDiskAccess: Bool?, isConnected: Bool, hostName: String, appName: String) -> Self? {
        guard isConnected, fullDiskAccess == false else { return nil }
        return Self(
            title: titleText,
            steps: String(localized: """
                On \(hostName), open System Settings › Privacy & Security › Full Disk Access and turn on \(appName), \
                adding it with the + button if it isn't listed. \
                Folders like Desktop, Documents and Downloads otherwise ask for access on its screen.
                """),
            rowWarning: String(localized: """
                No Full Disk Access: on \(hostName), turn on \(appName) in System Settings › Privacy & Security › \
                Full Disk Access, adding it with the + button if it isn't listed
                """)
        )
    }
}
