import Foundation
import Observation
import PercolatorProtocol

/// A new session's first prompt, from the moment `DaemonStore.createSession` sees the session listed until its core
/// agent's conversation shows anything (the daemon publishes the prompt only once the agent has started): its transcript
/// draws it faded meanwhile, as `AgentSession.sending`. Client-local, never daemon state.
@MainActor @Observable public final class StartingPrompts {
    private var prompts: [AgentID: UserMessage] = [:]

    public init() {}

    public func prompt(for agent: AgentID) -> UserMessage? { prompts[agent] }

    func set(_ prompt: UserMessage, for agent: AgentID) { prompts[agent] = prompt }

    /// The prompt landed (or never will: the create failed, or its first turn couldn't start).
    func remove(_ agent: AgentID) {
        guard prompts[agent] != nil else { return }
        prompts[agent] = nil
    }

    /// Sessions changed: a first prompt goes when its agent couldn't start (`lastExit`, a launch failure after the create
    /// answered: nothing will show the prompt) or its session went.
    func settle(_ changed: [(old: Session?, new: Session?)]) {
        guard !prompts.isEmpty else { return }
        for (old, new) in changed {
            for agent in (new ?? old)?.agents ?? [] where prompts[agent.id] != nil {
                if new == nil || new?.status == .archived || agent.lastExit != nil { remove(agent.id) }
            }
        }
    }

    /// The message drawn for a create's first prompt; nil without one.
    static func message(text: String?, attachments: [PromptAttachment]?) -> UserMessage? {
        let attachments = attachments.flatMap { $0.isEmpty ? nil : $0 }
        guard text?.isEmpty == false || attachments != nil else { return nil }
        return UserMessage(
            id: "starting-" + UUID().uuidString.lowercased(), text: text ?? "", parentToolUseID: nil, attachments: attachments)
    }
}
