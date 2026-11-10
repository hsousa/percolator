import Foundation
import PercolatorUI

/// `AccountsPane`'s decisions, apart from the view so the unit tests can pin them.
enum AccountsPaneModel {
    /// The remove confirmation's message: names the host the account folder is deleted from.
    static func removeMessage(label: String, hostName: String, isLocal: Bool) -> String {
        let trimmed = hostName.trimmingCharacters(in: .whitespacesAndNewlines)
        let host = isLocal ? String(localized: "This Mac") : (trimmed.isEmpty ? String(localized: "that host") : trimmed)
        return String(localized: "\(label)'s account folder is deleted from \(host).")
    }

    @MainActor static func removeMessage(label: String, scope: HostScope) -> String {
        removeMessage(label: label, hostName: scope.connection.name, isLocal: scope.ref == .local)
    }

    /// Edits (add, remove, rename, default, sign in) are refused while the host reconnects.
    static func canEdit(readOnly: Bool) -> Bool { !readOnly }
}
