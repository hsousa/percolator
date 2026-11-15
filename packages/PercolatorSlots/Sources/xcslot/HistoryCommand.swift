import Foundation
import Slots

/// `xcslot history [--json] [--pool P]`: the finished queued runs (`RunHistory`), oldest first, each with its key's
/// `WeightSuggestion` (from the whole history, today's cores and budgets). Read-only.
enum HistoryCommand {
    static func run(json: Bool, pool: String?, environment: [String: String]) -> Int32 {
        let store = SlotStore(root: SlotStore.defaultRoot(environment: environment))
        let all = store.history.records()
        let suggestions = WeightSuggestion.suggestions(all, cores: ProcessInfo.processInfo.activeProcessorCount) {
            store.budget(pool: $0, environment: environment)
        }
        let records = pool.map { pool in all.filter { $0.pool == pool } } ?? all
        guard json else {
            Console.out(RunHistory.table(records, suggestions: suggestions))
            return ExitCode.ok
        }
        do {
            Console.out(try JSONOutput.encode(records.map { RunHistory.Entry(record: $0, suggestedWeight: suggestions[WeightSuggestion.Key($0)]) }))
        } catch {
            Console.error("xcslot: \(error.reason)")
            return ExitCode.failure
        }
        return ExitCode.ok
    }
}
