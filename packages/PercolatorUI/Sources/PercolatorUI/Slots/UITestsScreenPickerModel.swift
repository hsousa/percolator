import Foundation

/// The "UI tests without a VM" picker of a project's settings (#1011): whether the project's Mac UI tests may take this
/// host's screen when there is no VM for them. Default (nil): agents never do, the person's terminals follow the
/// checkout's `.percolator.json`.
public struct UITestsScreenPickerModel: Equatable, Sendable {
    public struct Option: Identifiable, Equatable, Sendable {
        /// What `project.setUITestsScreen` stores; nil = Default.
        public let choice: Bool?
        public let title: String
        public var id: String { choice.map { $0 ? "allowed" : "never" } ?? "default" }
    }

    public static let title = String(localized: "UI tests without a VM", bundle: #bundle)
    public static let notice = String(
        localized: "Applies to new agents and terminals. Without a VM, a Mac UI test runs on this Mac's screen only when allowed here.",
        bundle: #bundle)

    public let options: [Option]
    public let selection: Bool?

    public init(choice: Bool?) {
        selection = choice
        options = [
            Option(choice: nil, title: String(localized: "Default (agents: VM only)", bundle: #bundle)),
            Option(choice: true, title: String(localized: "May use this screen", bundle: #bundle)),
            Option(choice: false, title: String(localized: "Never on this screen", bundle: #bundle)),
        ]
    }
}
