import Foundation
import PercolatorProtocol

/// The disk tools (#810, ADR 0018): this session's own checkout only. `disk_usage` measures it; `disk_prune` applies the
/// project's declared `disk.disposable` rules and the built-in VM results one to it (ignored files only, no symlink followed, live `.running` folders and
/// a running build kept). The daemon refuses everything else (`RequestHandler.allows`).
public enum DiskTools {
    public static let all: [ToolDefinition] = [usage, prune]

    static let usage = ToolDefinition(
        name: "disk_usage",
        description: """
            Measure this Percolator session's own checkout: the folder, its Xcode DerivedData and simulators, what the \
            project declares disposable (disk.disposable in .percolator.json), old VM test results, and this checkout's private simulators \
            unused for 14 days, which a disk_prune would remove now, and the \
            volume's free space against the low-space threshold. Scans now (may take a while on a big checkout).
            """,
        inputSchema: SimulatorTools.schema([:])
    ) { arguments, context in
        _ = try Arguments(arguments, allowed: [])
        return ToolResult(text: describe(try await context.diskUsage()))
    }

    static let prune = ToolDefinition(
        name: "disk_prune",
        description: """
            Delete what this Percolator session's project declares disposable (disk.disposable) and old VM test results \
            (.build/xcslot-vm/results, newest kept) from this session's own checkout, and its private simulators unused for 14 days, as the daemon's own cleanup would: ignored files only, never through a symlink, never a folder \
            holding a live .running marker, nothing while a build runs in the checkout. Use it after heavy runs (tests, \
            VM or perf runs) left big output, never as a routine step. dry_run lists what would go without deleting.
            """,
        inputSchema: SimulatorTools.schema([
            "dry_run": .object(["type": .string("boolean"), "description": .string("List what would be deleted; delete nothing. Default false.")]),
        ])
    ) { arguments, context in
        let args = try Arguments(arguments, allowed: ["dry_run"])
        let dryRun = try args.optionalBool("dry_run") ?? false
        return ToolResult(text: describe(try await context.diskPrune(dryRun: dryRun)))
    }

    // MARK: Text

    static func bytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
    }

    /// Paths are file names from the checkout: one line each, sanitized; a full list says it may be cut.
    static func pathLines(_ paths: [String]) -> [String] {
        var lines = paths.map { "  " + SimulatorFormat.sanitized($0, max: 300) }
        if paths.count >= DiskReclaimEntry.maxPaths { lines.append("  (the first \(DiskReclaimEntry.maxPaths) shown; there may be more)") }
        return lines
    }

    static func describe(_ usage: DiskUsage) -> String {
        var lines: [String] = []
        for checkout in usage.checkouts {
            lines.append("This session's checkout \(SimulatorFormat.sanitized(checkout.path, max: 1000)):")
            lines.append("- folder: \(bytes(checkout.worktreeBytes)) (ignored files included, nested checkouts not)")
            lines.append("- Xcode DerivedData: \(bytes(checkout.derivedDataBytes))")
            lines.append("- simulators registered to it: \(bytes(checkout.simulatorBytes))")
            if let paths = checkout.disposablePaths, paths.isEmpty {
                lines.append("- declared disposable: nothing to delete now")
            } else if let paths = checkout.disposablePaths {
                lines.append("- disposable (declared paths, old VM test results, unused private simulators), a disk_prune would delete \(bytes(checkout.disposableBytes)):")
                lines += pathLines(paths)
            } else {
                lines.append("- declared disposable: unknown (no disk.disposable rules and nothing else to delete, or what is in use can't be told now)")
            }
            if checkout.vmResultsNotIgnored == true {
                lines.append("- old VM test results in .build/xcslot-vm/results stay: git doesn't ignore .build/")
            }
        }
        if usage.checkouts.isEmpty { lines.append("No checkout found for this session.") }
        for volume in usage.volumes {
            var line = "Volume \(SimulatorFormat.sanitized(volume.path, max: 1000)): \(bytes(volume.freeBytes)) free of \(bytes(volume.totalBytes))"
            if let threshold = volume.lowSpaceBytes {
                line += volume.freeBytes < threshold
                    ? "; BELOW the low-space threshold \(bytes(threshold)) (the daemon frees what it may)"
                    : "; low-space threshold \(bytes(threshold))"
            } else {
                line += "; the low-space monitor is off"
            }
            lines.append(line + ".")
        }
        return lines.joined(separator: "\n")
    }

    static func describe(_ result: DiskReclaimResult) -> String {
        guard let entry = result.entries.first else { return "Nothing to delete now." }
        switch entry.outcome {
        case .candidate:
            return (["A prune would delete \(bytes(entry.bytes)) from this session's checkout:"] + pathLines(entry.paths ?? []))
                .joined(separator: "\n")
        case .removed:
            return (["Deleted \(bytes(entry.bytes)) from this session's checkout:"] + pathLines(entry.paths ?? []))
                .joined(separator: "\n")
        case .skipped:
            let reason = entry.reason.map { SimulatorFormat.sanitized($0, max: 300) } ?? "nothing to delete now"
            return "Nothing deleted: \(reason)."
        }
    }
}
