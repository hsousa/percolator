import Foundation
import Slots

/// `xcslot history [--json] [--pool P]`: the finished queued runs (`RunHistory`), oldest first. Read-only.
enum HistoryCommand {
    static func run(json: Bool, pool: String?, environment: [String: String]) -> Int32 {
        var records = SlotStore(root: SlotStore.defaultRoot(environment: environment)).history.records()
        if let pool { records.removeAll { $0.pool != pool } }
        guard json else {
            Console.out(RunHistory.table(records))
            return ExitCode.ok
        }
        do {
            Console.out(try JSONOutput.encode(records))
        } catch {
            Console.error("xcslot: \(error.reason)")
            return ExitCode.failure
        }
        return ExitCode.ok
    }
}
