import Foundation
import Testing
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct NamingPromptTests {
    @Test func systemIsTheSpecSentence() {
        #expect(NamingPrompt.system == #"You name coding sessions. Reply with only a JSON object {"title": ..., "branch": ...}. No tools, no explanation."#)
    }

    @Test func userEndsWithTheTask() {
        let text = NamingPrompt.user(task: "fix the crash", instructions: nil)
        #expect(text.hasSuffix("Task: fix the crash"))
        #expect(text.hasPrefix("Name this coding session.\nRules:\n"))
    }

    @Test func userHasEveryFewShotExample() {
        let text = NamingPrompt.user(task: "x", instructions: nil)
        for example in [
            "Task: the app crashes on first launch when the keychain item is missing\n{\"title\": \"Fix Keychain Launch Crash\", \"branch\": \"fix-keychain-launch-crash\"}",
            "Task: add a toggle to group projects by their parent folder in the sidebar\n{\"title\": \"Group Projects by Folder\", \"branch\": \"group-projects-by-folder\"}",
            "Task: why is scrolling the transcript janky with big tables?\n{\"title\": \"Transcript Scroll Performance\", \"branch\": \"transcript-scroll-performance\"}",
            "Task: clean up\n{\"title\": \"Tidy Up Codebase\", \"branch\": \"tidy-up-codebase\"}"
        ] {
            #expect(text.contains(example))
        }
        #expect(text.contains("\n\nExamples:\n"))
    }

    @Test func instructionsAppearOnlyWhenGiven() {
        let without = NamingPrompt.user(task: "t", instructions: nil)
        let with = NamingPrompt.user(task: "t", instructions: "Prefer French.")
        #expect(!without.contains("Prefer French."))
        #expect(with.contains("- An issue number is added separately; never include one.\nPrefer French.\n\nExamples:"))
        #expect(with.hasSuffix("Task: t"))
    }

    @Test func blankInstructionsAreTreatedAsNone() {
        #expect(NamingPrompt.user(task: "t", instructions: "  \n ") == NamingPrompt.user(task: "t", instructions: nil))
    }

    @Test func aTaskWithNewlinesIsKeptVerbatim() {
        #expect(NamingPrompt.user(task: "a\nb", instructions: nil).hasSuffix("Task: a\nb"))
    }

    /// The one-shot's user prompt, byte for byte (the on-device instructions share its rules and examples).
    @Test func userIsPinnedByteForByte() {
        let expected = """
        Name this coding session.
        Rules:
        - title: 3 to 5 words, Title Case. Start with a verb that names the outcome ("Add", "Improve", "Speed Up"; "Fix" only when something is broken, never for something new or improved); for a question or exploration use a noun phrase instead. Never use the words Session, Task, Help, Claude.
        - branch: 2 to 5 lowercase words joined by hyphens, the gist of the title. No type prefix (no feat/ or fix/), no slashes, no issue numbers.
        - Name what the work is about and its outcome. Leave out how the agent is told to work (proceed, use your best recommendation, run a command when done, review, commit, open a PR) unless that is the work itself.
        - Keep the user's own names for files, types and features (WebSocket, DaemonStore, keychain).
        - An issue number is added separately; never include one.
        Prefer French.

        Examples:
        Task: the app crashes on first launch when the keychain item is missing
        {"title": "Fix Keychain Launch Crash", "branch": "fix-keychain-launch-crash"}
        Task: add a toggle to group projects by their parent folder in the sidebar
        {"title": "Group Projects by Folder", "branch": "group-projects-by-folder"}
        Task: why is scrolling the transcript janky with big tables?
        {"title": "Transcript Scroll Performance", "branch": "transcript-scroll-performance"}
        Task: clean up
        {"title": "Tidy Up Codebase", "branch": "tidy-up-codebase"}

        Task: fix the crash
        """
        #expect(NamingPrompt.user(task: "fix the crash", instructions: " Prefer French. ") == expected)
    }

    // MARK: On-device

    @Test func onDeviceInstructionsCarryTheRulesAndExamplesWithoutJSONWording() {
        let text = NamingPrompt.onDeviceInstructions(instructions: nil)
        #expect(text.hasPrefix("You name coding sessions."))
        #expect(text.contains("- title: 3 to 5 words, Title Case."))
        #expect(text.contains("- branch: 2 to 5 lowercase words joined by hyphens"))
        #expect(text.contains("- An issue number is added separately; never include one."))
        for (task, title, branch) in [
            ("the app crashes on first launch when the keychain item is missing", "Fix Keychain Launch Crash", "fix-keychain-launch-crash"),
            ("add a toggle to group projects by their parent folder in the sidebar", "Group Projects by Folder", "group-projects-by-folder"),
            ("why is scrolling the transcript janky with big tables?", "Transcript Scroll Performance", "transcript-scroll-performance"),
            ("clean up", "Tidy Up Codebase", "tidy-up-codebase")
        ] {
            #expect(text.contains("Task: \(task)\nTitle: \(title)\nBranch: \(branch)"))
        }
        #expect(!text.contains("JSON"))
        #expect(!text.contains("{"))
    }

    @Test func onDeviceInstructionsAddTheConfiguredInstructionsAfterTheRules() throws {
        let text = NamingPrompt.onDeviceInstructions(instructions: "Prefer French.")
        let lastRule = try #require(NamingPrompt.onDeviceRules.last)
        #expect(text.contains("\(lastRule)\nPrefer French.\n\nExamples:"))
        #expect(NamingPrompt.onDeviceInstructions(instructions: " \n") == NamingPrompt.onDeviceInstructions(instructions: nil))
    }

    @Test func onDeviceInstructionsForbidInventingDetailsForVagueTasks() {
        let text = NamingPrompt.onDeviceInstructions(instructions: nil)
        for rule in NamingPrompt.onDeviceRules { #expect(text.contains(rule)) }
        #expect(text.contains("never invent files, types or features"))
        #expect(text.contains("- Keep the user's own names for files, types and features.\n"))
        #expect(!text.contains("WebSocket, DaemonStore"))
        // The one-shot prompt is pinned and never gets them.
        #expect(!NamingPrompt.user(task: "x", instructions: nil).contains("never invent"))
    }

    @Test func onDevicePromptIsTheTaskAlone() {
        #expect(NamingPrompt.onDevicePrompt(task: "fix the crash") == "Task: fix the crash")
    }
}
