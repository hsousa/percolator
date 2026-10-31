import Foundation

/// The one-shot's prompts (spec §2 "One-shot"). Pure text, no I/O.
enum NamingPrompt {
    static let system = #"You name coding sessions. Reply with only a JSON object {"title": ..., "branch": ...}. No tools, no explanation."#

    /// `task` is the prompt with its reference removed, or the resolved issue title. `instructions` (global config) is
    /// added after the rules when it has text.
    static func user(task: String, instructions: String?) -> String {
        var lines = [
            "Name this coding session.",
            "Rules:",
            "- title: 3 to 5 words, Title Case. Start with a verb that names the outcome (\"Fix\", \"Add\", \"Speed Up\"); "
                + "for a question or exploration use a noun phrase instead. Never use the words Session, Task, Help, Claude.",
            "- branch: 2 to 5 lowercase words joined by hyphens, the gist of the title. No type prefix (no feat/ or fix/), no slashes, no issue numbers.",
            "- Keep the user's own names for files, types and features (WebSocket, DaemonStore, keychain).",
            "- An issue number is added separately; never include one."
        ]
        if let extra = instructions?.trimmingCharacters(in: .whitespacesAndNewlines), !extra.isEmpty {
            lines.append(extra)
        }
        lines += [
            "",
            "Examples:",
            "Task: the app crashes on first launch when the keychain item is missing",
            #"{"title": "Fix Keychain Launch Crash", "branch": "fix-keychain-launch-crash"}"#,
            "Task: add a toggle to group projects by their parent folder in the sidebar",
            #"{"title": "Group Projects by Folder", "branch": "group-projects-by-folder"}"#,
            "Task: why is scrolling the transcript janky with big tables?",
            #"{"title": "Transcript Scroll Performance", "branch": "transcript-scroll-performance"}"#,
            "Task: clean up",
            #"{"title": "Tidy Up Codebase", "branch": "tidy-up-codebase"}"#,
            "",
            "Task: \(task)"
        ]
        return lines.joined(separator: "\n")
    }
}
