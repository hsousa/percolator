import Foundation
import Slots

/// The host build's products as its own run left them: another run of the checkout may rebuild the same DerivedData
/// while this one waits for a seat. `<root>/.build/xcslot-vm/products/<pid of the run>`, removed by the stage.
enum VMSnapshot {
    static let variable = "XCSLOT_VM_SNAPSHOT"

    /// This run's folder (not yet there), after removing those of dead runs.
    static func prepare(root: String) -> String {
        let folder = "\(root)/\(VMPlan.directory)/products"
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [] {
            if let pid = pid_t(name), pid > 0, kill(pid, 0) != 0, errno == ESRCH { remove("\(folder)/\(name)") }
        }
        // Our pid stays ours through the `exec`s up to the seat's ticket, which outlives the stage.
        let own = "\(folder)/\(getpid())"
        remove(own)
        return own
    }

    static func remove(_ path: String) { try? FileManager.default.removeItem(atPath: path) }
}

/// `xcslot vm build --derived D -- xcodebuild …` (hidden): the host build and, still under its ticket (which holds the
/// build folder), the snapshot of its products (a clone on APFS).
enum VMBuild {
    static func execute(_ arguments: [String], environment: [String: String], dispositions: SignalDispositions) -> Int32 {
        guard arguments.count > 3, arguments[0] == "--derived", arguments[2] == "--", let snapshot = environment[VMSnapshot.variable] else {
            Console.error("xcslot: vm build: run it as `xcslot vm test`")
            return ExitCode.usage
        }
        let steps = VMSteps(environment: environment, dispositions: dispositions)
        let command = JobsFlag.command(Array(arguments.dropFirst(3)), jobs: JobsFlag.inherited(environment["XCSLOT_JOBS"]))
        let status = steps.run(command)
        guard status == 0 else { return steps.interrupted.map { 128 + $0 } ?? status }
        let products = "\(arguments[1])/Build/Products"
        guard FileManager.default.fileExists(atPath: products) else { return status }
        do {
            try FileManager.default.createDirectory(
                at: URL(fileURLWithPath: snapshot).deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try FileManager.default.copyItem(atPath: products, toPath: snapshot)
        } catch {
            Console.error("xcslot: vm build failed: cannot keep the products: \(error.localizedDescription)")
            return ExitCode.failure
        }
        return status
    }
}
