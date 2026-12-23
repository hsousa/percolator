import Foundation
import Slots
import SlotsClient

/// `xcslot derived-data delete --json (--inside P | --gone)` (#1221, `DerivedDataAPI`): one `derivedDataChanges` document;
/// exit 1 when a folder couldn't be deleted.
enum DerivedDataCommand {
    static func delete(_ target: DerivedDataAPI.Target, api: Int?, environment: [String: String]) -> Int32 {
        if let refusal = APIVersion.refusal(api) { return refusal }
        let context = context(environment)
        var target = target
        if case .inside(let root) = target {
            let path = Paths.canonical(root)
            let home = environment["HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? NSHomeDirectory()
            if DerivedDataAPI.refusesInside(path, home: home, derivedDataRoot: context.derivedDataRoot) {
                Console.error("xcslot: derived-data delete: --inside \(path) holds every workspace")
                return ExitCode.usage
            }
            target = .inside(path)
        }
        let changes = DerivedDataAPI.delete(target, context: context)
        do {
            Console.out(try SlotsAPI.line(changes))
        } catch {
            Console.error("xcslot: \(error)")
            return ExitCode.failure
        }
        return changes.failed.isEmpty ? ExitCode.ok : ExitCode.failure
    }

    /// Records where a queued `xcodebuild` builds, for the checkout it runs in: the cwd's own (a session may build a
    /// second worktree, whose workspace never lies inside `XCSLOT_CHECKOUT`), else `XCSLOT_CHECKOUT`.
    static func record(_ probe: BuildState.Probe?, identity: WorkspaceIdentity, environment: [String: String]) {
        guard case .xcode? = probe else { return }
        let named = environment["XCSLOT_CHECKOUT"].flatMap { $0.isEmpty ? nil : Paths.canonical($0) }
        let checkout = WorkspaceIdentity.isCheckoutRoot(identity.worktree) ? identity.worktree : named ?? identity.worktree
        DerivedDataAPI.record(probe, checkout: checkout, context: context(environment))
    }

    static func context(_ environment: [String: String]) -> DerivedDataAPI.Context {
        DerivedDataAPI.Context(
            registry: SlotStore(root: SlotStore.defaultRoot(environment: environment)).derivedData,
            derivedDataRoot: DerivedData.root(environment: environment))
    }
}
