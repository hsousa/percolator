import Foundation
import Slots

/// Xcode's DerivedData root (#751): `XCSLOT_DERIVED_DATA_ROOT` (test hook), else Xcode's custom location when absolute
/// (a workspace-relative one -> the default, so its runs read as cold), else `~/Library/Developer/Xcode/DerivedData`.
enum DerivedData {
    static func root(environment: [String: String]) -> String {
        if let root = environment["XCSLOT_DERIVED_DATA_ROOT"], !root.isEmpty { return root }
        if let custom = UserDefaults(suiteName: "com.apple.dt.Xcode")?.string(forKey: "IDECustomDerivedDataLocation"), custom.hasPrefix("/") {
            return custom
        }
        return NSHomeDirectory() + "/Library/Developer/Xcode/DerivedData"
    }
}

/// `xcslot cold-state [--] cmd args…` (hidden, #751): what `run` would detect for the command here: `cold <folder>`,
/// `warm <folder>` or `unknown`. `scripts/tests/test-xcslot-cold.sh` compares the folder with `-showBuildSettings`.
enum ColdStateCommand {
    static func run(command: [String], environment: [String: String]) -> Int32 {
        let probe = BuildState.probe(
            command: command, environment: environment, cwd: Paths.currentDirectory.path,
            derivedDataRoot: DerivedData.root(environment: environment)
        ) { (try? FileManager.default.contentsOfDirectory(atPath: $0)) ?? [] }
        guard let probe else {
            Console.out("unknown")
            return ExitCode.ok
        }
        let folder: String
        switch probe {
        case .swiftPM(let scratch): folder = scratch
        case .xcode(let derivedData, _): folder = derivedData
        case .folder(let path): folder = path
        }
        Console.out("\(BuildState.isCold(probe) ? "cold" : "warm") \(folder)")
        return ExitCode.ok
    }
}
