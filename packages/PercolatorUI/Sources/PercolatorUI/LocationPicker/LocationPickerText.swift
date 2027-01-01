import Foundation
import PercolatorClient
import PercolatorProtocol

/// What the location picker says about the chosen folder (#1725). Pure; the forms and an agent's request say the same.
public enum LocationPickerText {
    public struct Status: Equatable, Sendable {
        public let text: String
        public let isProblem: Bool
    }

    /// Where the project would go, or why it can't. `name`: the project's folder name.
    public static func status(of destination: HostDestination, name: String?) -> Status {
        let path = HostBrowserModel.displayPath(destination.path, home: destination.home)
        let parent = HostBrowserModel.displayPath(destination.parent, home: destination.home)
        return switch destination.state {
        case .newFolder where destination.createsParent:
            Status(text: String(localized: "\(path) will be created, with the folders it needs.", bundle: #bundle), isProblem: false)
        case .newFolder where name == nil: Status(text: path, isProblem: false)
        case .newFolder: Status(text: String(localized: "\(path) will be created.", bundle: #bundle), isProblem: false)
        case .emptyFolder: Status(text: String(localized: "\(path) is empty and will be used.", bundle: #bundle), isProblem: false)
        case .notEmpty: Status(text: String(localized: "\(path) already exists and isn’t empty.", bundle: #bundle), isProblem: true)
        case .notAFolder: Status(text: String(localized: "\(path) isn’t a folder.", bundle: #bundle), isProblem: true)
        case .notWritable: Status(text: String(localized: "Percolator can’t write to \(parent).", bundle: #bundle), isProblem: true)
        case .invalidName:
            Status(text: String(localized: "“\(name ?? "")” can’t be used as a folder name.", bundle: #bundle), isProblem: true)
        case .unchecked: Status(text: String(localized: "\(path) will be checked when you choose it.", bundle: #bundle), isProblem: false)
        case .unknown: Status(text: String(localized: "The project can’t go there.", bundle: #bundle), isProblem: true)
        }
    }

    /// The picker's line: the daemon's answer or refusal; nil while it is being asked.
    @MainActor static func status(of picker: LocationPickerModel) -> Status? {
        if let error = picker.error { return Status(text: ErrorMessage.folderText(for: error, hostName: picker.hostName), isProblem: true) }
        return picker.destination.map { status(of: $0, name: picker.name) }
    }
}
