import Foundation
import Slots

/// `xcslot prioritize <worktree> [--for D]` (default 30 min) / `--clear`: writes or removes every pool's `priority`.
enum PrioritizeCommand {
    static func run(worktree: String, duration: Duration?, clear: Bool, environment: [String: String]) -> Int32 {
        let store = SlotStore(root: SlotStore.defaultRoot(environment: environment))
        do {
            if clear {
                try store.clearPriority()
                Console.error("xcslot: priority cleared")
                return ExitCode.ok
            }
            let path = Paths.canonical(worktree)
            let length = duration ?? CLIParse.defaultPriority
            let until = Date().addingTimeInterval(TimeInterval(length.components.seconds))
            try store.setPriority(worktree: path, until: until)
            Console.error("xcslot: prioritized \(path) until \(until.formatted(date: .omitted, time: .shortened))")
            return ExitCode.ok
        } catch {
            Console.error("xcslot: queue unavailable (\(error.reason))")
            return ExitCode.failure
        }
    }
}
