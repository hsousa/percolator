import Foundation
import Testing
@testable import PercolatorCore

/// The live Core Audio layer of the simulator muting (#1612). Reading and listening change nothing on the Mac.
@Suite(.timeLimit(.minutes(1))) struct CoreAudioSimulatorsTests {
    @Test func theProcessListIsReadAndListenedTo() async throws {
        let audio = CoreAudioSimulators()
        let processes = await BlockingIO.runToCompletion { audio.processes() }
        #expect(processes?.allSatisfy { $0.pid > 0 && $0.object != 0 } != false)
        let listening = Task { for await _ in audio.changes() {} }
        listening.cancel()
        await listening.value
    }

    /// Opt-in (`PERCOLATOR_REAL_AUDIO=<udid of a booted simulator>`): its processes are found, and each takes a mute and
    /// gives it back; no other simulator is touched. Whether it is silent can only be heard (`docs/internals/simulators.md`).
    @Test(.enabled(if: ProcessInfo.processInfo.environment["PERCOLATOR_REAL_AUDIO"] != nil))
    func aBootedSimulatorsProcessesAreFoundAndMuted() async throws {
        let udid = try #require(ProcessInfo.processInfo.environment["PERCOLATOR_REAL_AUDIO"]).uppercased()
        let audio = CoreAudioSimulators()
        let failures = await BlockingIO.runToCompletion { () -> [String]? in
            guard let processes = audio.processes() else { return nil }
            let found = LiveSimulatorProcesses().simulators(of: processes.map(\.pid)).found
            let own = processes.filter { found[$0.pid]?.udid == udid }
            guard !own.isEmpty else { return ["no audio process in \(udid)"] }
            return own.compactMap { process in
                do {
                    let mute = try audio.mute(process)
                    mute.release()
                    mute.release()
                    return nil
                } catch { return "\(process.pid): \(error)" }
            }
        }
        #expect(failures == [])
    }
}
