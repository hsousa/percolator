import Foundation
import Slots
import SlotsClient

/// `xcslot prioritize <worktree> [--minutes N | --for D] [--exclude P]… [--json [--api N]]` (default 30 min) /
/// `--clear`: writes or removes every pool's `priority`. `--json`: the `prioritized` document, else an `error` one.
enum PrioritizeCommand {
    static func run(
        worktree: String, duration: Duration?, clear: Bool, exclude: [String], json: Bool, api: Int?, environment: [String: String]
    ) -> Int32 {
        if json, let refusal = APIVersion.refusal(api) { return refusal }
        let store = SlotStore(root: SlotStore.defaultRoot(environment: environment))
        if clear {
            do {
                try store.clearPriority()
            } catch {
                Console.error("xcslot: queue unavailable (\(error.reason))")
                return ExitCode.failure
            }
            Console.error("xcslot: priority cleared")
            return ExitCode.ok
        }
        let result = QueueAPI.prioritize(
            worktree: Paths.canonical(worktree), duration: duration ?? CLIParse.defaultPriority, exclude: exclude.map(Paths.canonical),
            store: store)
        if json { return QueueDocument.print(result) }
        switch result {
        case .success(let priority):
            Console.error("xcslot: prioritized \(priority.worktree) until \(priority.until.formatted(date: .omitted, time: .shortened))")
            return ExitCode.ok
        case .failure(let error):
            Console.error("xcslot: \(error.message)")
            return ExitCode.failure
        }
    }
}

/// `xcslot cancel <pool>:<seq> --json [--api N]`: SIGTERMs the job's run (`QueueAPI.cancel`); the `cancelled` document,
/// else an `error` one.
enum CancelCommand {
    static func run(pool: String, seq: UInt64, api: Int?, environment: [String: String]) -> Int32 {
        if let refusal = APIVersion.refusal(api) { return refusal }
        let store = SlotStore(root: SlotStore.defaultRoot(environment: environment), liveness: .cli(environment: environment))
        return QueueDocument.print(QueueAPI.cancel(pool: pool, seq: seq, store: store))
    }
}

/// `xcslot budget <pool> <n> --json [--api N]` (`QueueAPI.setBudget`): the `budget` document, else an `error` one.
enum BudgetCommand {
    static func run(pool: String, budget: Int, api: Int?, environment: [String: String]) -> Int32 {
        if let refusal = APIVersion.refusal(api) { return refusal }
        let store = SlotStore(root: SlotStore.defaultRoot(environment: environment))
        return QueueDocument.print(QueueAPI.setBudget(pool: pool, budget: budget, store: store))
    }
}

/// `xcslot cores <auto|all|fair|N> --json [--api N]` (`QueueAPI.setCoresPerBuild`): the `cores` document, else an
/// `error` one.
enum CoresCommand {
    static func run(_ setting: SlotsCoresPerBuild, api: Int?, environment: [String: String]) -> Int32 {
        if let refusal = APIVersion.refusal(api) { return refusal }
        let store = SlotStore(root: SlotStore.defaultRoot(environment: environment))
        return QueueDocument.print(QueueAPI.setCoresPerBuild(setting, store: store))
    }
}

/// One document line on stdout: the result's, or its `error` one (message on stderr too, exit 1).
enum QueueDocument {
    static func print(_ result: Result<some Encodable, SlotsQueueError>) -> Int32 {
        do {
            switch result {
            case .success(let document):
                Console.out(try SlotsAPI.line(document))
                return ExitCode.ok
            case .failure(let error):
                Console.error("xcslot: \(error.message)")
                Console.out(try SlotsAPI.line(error))
                return ExitCode.failure
            }
        } catch {
            Console.error("xcslot: \(error)")
            return ExitCode.failure
        }
    }
}
