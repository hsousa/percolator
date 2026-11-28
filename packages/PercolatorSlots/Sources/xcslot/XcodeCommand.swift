import Foundation
import Slots
import SlotsClient

/// `xcslot xcode list [--json [--api N]]` (ADR 0031) and the Xcode facts the shims read: Spotlight by bundle id plus
/// `/Applications` and `~/Applications` (Spotlight off still finds those), `xcode-select -p`, this process's `DEVELOPER_DIR`.
enum XcodeCommand {
    /// Tests: search only these `:`-separated folders (no Spotlight, no default folders).
    static let searchVariable = "XCSLOT_XCODE_DIRS"
    static let queryTimeout = 5

    static func list(json: Bool, api: Int?, environment: [String: String]) -> Int32 {
        if json, let refusal = APIVersion.refusal(api) { return refusal }
        let xcodes = installed(environment: environment)
        guard json else {
            Console.out(render(xcodes))
            return ExitCode.ok
        }
        do {
            Console.out(try SlotsAPI.line(SlotsXcodes(xcodes: xcodes)))
        } catch {
            Console.error("xcslot: \(error.reason)")
            return ExitCode.failure
        }
        return ExitCode.ok
    }

    /// Also the active and selected bundles wherever they live (an unindexed folder or volume); the selected one only
    /// outside tests (`XCSLOT_XCODE_DIRS`: it is this Mac's).
    static func installed(environment: [String: String]) -> [InstalledXcode] {
        let selected = selected()
        let active = environment[XcodeShimChoice.variable].flatMap { $0.isEmpty ? nil : $0 }
        let testing = environment[searchVariable].map { !$0.isEmpty } ?? false
        let own = [active, testing ? nil : selected].compactMap { $0.flatMap(XcodeInventory.appPath(developerDir:)) }
        return XcodeInventory.list(candidates: candidates(environment: environment) + own, selected: selected, active: active)
    }

    /// The shims' choice from the `.xcode-version` nearest `directory` (up to its checkout's top).
    static func shimChoice(directory: URL, environment: [String: String]) -> XcodeShimChoice.Outcome {
        XcodeShimChoice.resolve(environment: environment, file: {
            let start = VMHost.canonical(directory.path)
            let root = WorkspaceIdentity.detect(from: directory).worktree
            guard let path = XcodeVersionFile.locate(from: start, root: root, exists: { access($0, F_OK) == 0 }) else { return .none }
            guard let data = FileManager.default.contents(atPath: path) else { return .unreadable }
            return .contents(String(decoding: data, as: UTF8.self))
        }, xcodes: { installed(environment: environment) })
    }

    private static func candidates(environment: [String: String]) -> [String] {
        if let folders = environment[searchVariable], !folders.isEmpty {
            return folders.split(separator: ":").flatMap { XcodeInventory.apps(in: String($0)) }
        }
        let home = environment["HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? NSHomeDirectory()
        let spotlight = SimCommand.run(
            "/usr/bin/mdfind", ["kMDItemCFBundleIdentifier == '\(XcodeInventory.bundleIdentifier)'"], timeout: queryTimeout
        )
        let found = spotlight.launchError == nil && spotlight.status == 0
            ? String(decoding: spotlight.stdout, as: UTF8.self).split(separator: "\n").map(String.init) : []
        return found + XcodeInventory.apps(in: "/Applications") + XcodeInventory.apps(in: home + "/Applications")
    }

    /// `xcode-select -p` as if `DEVELOPER_DIR` were unset (it would echo it back).
    private static func selected() -> String? {
        var environment = ProcessInfo.processInfo.environment
        environment[XcodeShimChoice.variable] = nil
        let result = SimCommand.run("/usr/bin/xcode-select", ["-p"], timeout: queryTimeout, environment: environment)
        guard result.launchError == nil, result.status == 0 else { return nil }
        let path = String(decoding: result.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return path.isEmpty ? nil : path
    }

    /// `27.3 beta 2  27C5050a  /Applications/Xcode-beta.app  active` rows, newest first.
    static func render(_ xcodes: [InstalledXcode]) -> String {
        guard !xcodes.isEmpty else { return "no Xcode found" }
        let rows = xcodes.map { xcode in
            let flags = [xcode.selected ? "selected" : nil, xcode.active ? "active" : nil].compactMap(\.self).joined(separator: ", ")
            return [XcodeShimChoice.describe(xcode), xcode.build.isEmpty ? "-" : xcode.build, xcode.path, flags]
        }
        let widths = (0..<3).map { column in rows.map { $0[column].count }.max() ?? 0 }
        return rows.map { row in
            let padded = (0..<3).map { row[$0].padding(toLength: widths[$0], withPad: " ", startingAt: 0) }
            return (padded + (row[3].isEmpty ? [] : [row[3]])).joined(separator: "  ").trimmingCharacters(in: .whitespaces)
        }.joined(separator: "\n")
    }
}
