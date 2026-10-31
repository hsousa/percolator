import Foundation
import Testing
@testable import PercolatorCore

@Suite struct NamingPromptTests {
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
}
