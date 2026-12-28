import Foundation
import PercolatorClient
import PercolatorProtocol

extension BrowserNotesModel.Outcome {
    public static let show = "browser-notes-show"

    /// What became of the notes. `agent`: the recipient's name, when its session has others.
    public func card(agent: String?) -> Notice {
        let title: String, severity: Notice.Severity
        var actions: [Notice.Action] = []
        switch self {
        case .sent:
            title = agent.map { String(localized: "Notes sent to \($0).", bundle: #bundle) } ?? String(localized: "Notes sent to the agent.", bundle: #bundle)
            severity = .info
            actions = [.init(id: Self.show, title: String(localized: "Show", bundle: #bundle))]
        case .failed(let error):
            title = ErrorMessage.text(for: error)
            severity = .error
        case .full:
            title = String(localized: "A tab holds at most \(PromptNotes.maxNotes) notes. Send or remove some first.", bundle: #bundle)
            severity = .warning
        }
        return Notice(
            .browserNotes, severity, symbol: actions.isEmpty ? nil : "checkmark.circle.fill", symbolTint: actions.isEmpty ? nil : .success,
            title: title, titleID: "browser-notes-notice-title", titleLines: 2, actions: actions, isEvent: true)
    }
}

extension BrowserNotesModel {
    /// The tab's notice about its notes. `show`: opens the agent that got them.
    public func notice(in session: Session, providers: [ProviderInfo], show: @escaping @MainActor (AgentID) -> Void) -> NoticeItem? {
        guard let outcome else { return nil }
        guard case .sent(let agent) = outcome else {
            return NoticeItem(outcome.card(agent: nil), dismiss: { self.dismissOutcome() })
        }
        let name = session.agents.count > 1
            ? TabPresentation(surface: .agent(agent), session: session, providers: providers).title : nil
        return NoticeItem(outcome.card(agent: name), dismiss: { self.dismissOutcome() }, perform: { _, _ in
            self.dismissOutcome()
            show(agent)
        })
    }
}
