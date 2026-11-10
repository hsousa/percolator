import Foundation
import PercolatorProtocol

extension SimulatorService {
    /// Whether `udid` is booted (the lane watchdog acts only then), from the device list: a completed one is reused for
    /// `bootStateMaxAge` after it completed; while one is in flight every caller awaits that same list (no new `simctl
    /// list` until it finishes, however long it hangs). A failed list counts as booted: a broken `simctl` must not
    /// suppress recovery. A udid missing from the list is not booted.
    func isBooted(udid: String) async -> Bool {
        let states: [String: SimulatorBootState]?
        if let done = bootStates, done.at.duration(to: bootStateNow()) < bootStateMaxAge {
            states = done.states
        } else if let running = bootList {
            bootListWaiters += 1
            states = await running.value
            bootListWaiters -= 1
        } else {
            let provider = provider
            let task = Task { () -> [String: SimulatorBootState]? in
                let devices = try? await provider.devices()
                let result = devices.map { Dictionary($0.map { ($0.udid, $0.state) }, uniquingKeysWith: { first, _ in first }) }
                if let devices { noteListed(devices.map { ($0.udid, $0.state) }) }
                bootStates = (result, bootStateNow())
                bootList = nil
                return result
            }
            bootList = task
            states = await task.value
        }
        guard let states else { return true }
        return states[udid] == .booted
    }
}
