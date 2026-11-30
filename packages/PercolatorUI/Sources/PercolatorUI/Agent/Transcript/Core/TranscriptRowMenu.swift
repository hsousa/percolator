import Foundation
import PercolatorProtocol

/// A drawn row's menu (#739 Mac right-click, #985 iOS long-press): over a link Open Link (when the host opens links) and
/// Copy Link, then the row's `MessageActions` in their one declared order (Copy = the whole message). The title names
/// where the link goes (`LinkDestination`: iOS has no hover bubble).
@MainActor struct TranscriptRowMenu {
    enum Item {
        case openLink(URL)
        case copyLink(URL)
        case action(MessageAction)

        var id: String {
            switch self {
            case .openLink: "open-link"
            case .copyLink: "copy-link"
            case .action(let action): action.id
            }
        }

        var title: String {
            switch self {
            case .openLink: String(localized: "Open Link", bundle: #bundle)
            case .copyLink: String(localized: "Copy Link", bundle: #bundle)
            case .action(let action): action.title
            }
        }

        var symbol: String {
            switch self {
            case .openLink: "arrow.up.right.square"
            case .copyLink: "link"
            case .action(let action): action.symbol
            }
        }

        var isEnabled: Bool {
            if case .action(let action) = self { action.isEnabled } else { true }
        }

        /// A link item's `transcript-link-open`/`-copy`, an action's strip id (`message-action-<id>-<row>`).
        func accessibilityID(rowID: String) -> String {
            switch self {
            case .openLink: "transcript-link-open"
            case .copyLink: "transcript-link-copy"
            case .action(let action): "message-action-\(action.id)-\(rowID)"
            }
        }

        @MainActor func perform(openLink: (URL) -> Void, pasteboard: MessagePasteboard) {
            switch self {
            case .openLink(let url): openLink(url)
            case .copyLink(let url): pasteboard.setString(TranscriptRowMenu.copiedText(for: url))
            case .action(let action): action.perform()
            }
        }
    }

    let title: String?
    /// Non-empty sections, separated in the menu.
    let sections: [[Item]]

    var isEmpty: Bool { sections.isEmpty }

    init(link: URL?, opensLinks: Bool, actions: [MessageAction]) {
        var sections: [[Item]] = []
        if let link { sections.append(opensLinks ? [.openLink(link), .copyLink(link)] : [.copyLink(link)]) }
        if !actions.isEmpty { sections.append(actions.map(Item.action)) }
        self.sections = sections
        title = link.map(LinkDestination.text(forTranscriptLink:))
    }

    /// `row`'s menu (a message row's actions, none for other rows or nil).
    init(row: TranscriptRow?, link: URL?, opensLinks: Bool, context: MessageActionContext) {
        let actions = row.flatMap(MessageTarget.init(row:)).map { MessageActions.actions(for: $0, context: context) } ?? []
        self.init(link: link, opensLinks: opensLinks, actions: actions)
    }

    /// What Copy Link writes: a file link's workspace path, else the URL.
    nonisolated static func copiedText(for url: URL) -> String {
        if url.scheme == TranscriptFileLinks.scheme, let path = TranscriptFileLinks.path(ofLink: url) { return path }
        return url.absoluteString
    }
}
