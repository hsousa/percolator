import PercolatorProtocol
import SlotsClient

/// Disposable rules the daemon applies to every checkout it manages, with no project config (#1044, ADR 0029). The
/// sweeper's checks apply to them as to a project's: only ignored paths go, a live `.running` stays.
extension DisposableRule {
    /// `xcslot vm test`'s result folders (`<stamp>-<seq>`), newest 5 kept.
    static let vmResults = vmResults(keep: SlotsVMImages.defaultResultsKeep)

    static let builtIns = [vmResults]

    private static func vmResults(keep: Int) -> DisposableRule {
        var rule = DisposableRule(glob: ".build/xcslot-vm/results/[0-9]*-*", keep: keep)
        rule.builtIn = true
        return rule
    }

    /// The built-in rules, then the project's: a project rule with a built-in's glob replaces it. `vmResultsKeep` is
    /// `XCSLOT_VM_RESULTS_KEEP`, read as xcslot's own retention reads it (invalid = 5).
    static func effective(_ project: [DisposableRule], vmResultsKeep: String? = nil) -> [DisposableRule] {
        let own = [vmResults(keep: SlotsVMImages.resultsKeep(vmResultsKeep) ?? SlotsVMImages.defaultResultsKeep)]
        return own.filter { rule in !project.contains { $0.glob == rule.glob } } + project
    }
}
