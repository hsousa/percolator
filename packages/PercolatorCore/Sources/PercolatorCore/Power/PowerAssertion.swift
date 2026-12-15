import Foundation
import IOKit.pwr_mgt
import Synchronization

/// Keeps the Mac from idle sleep while held (#714); `KeepAwake` takes it, tests fake it.
protocol PowerAssertion: Sendable {
    /// Takes the assertion (a no-op while held); whether it is held now.
    func hold(reason: String) -> Bool
    /// Lets go of it (a no-op when not held).
    func release()
}

/// `kIOPMAssertionTypePreventUserIdleSystemSleep`: the system stays up while idle, the display may still sleep, and
/// closing the lid still sleeps the Mac. macOS drops it when the process exits, so a crashed daemon leaves nothing held.
/// Listed by `pmset -g assertions` under `reason`.
final class IdleSleepAssertion: PowerAssertion {
    private let id = Mutex<IOPMAssertionID?>(nil)

    func hold(reason: String) -> Bool {
        id.withLock { held in
            if held != nil { return true }
            var assertion = IOPMAssertionID(0)
            let result = IOPMAssertionCreateWithName(
                kIOPMAssertionTypePreventUserIdleSystemSleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                reason as CFString, &assertion)
            guard result == kIOReturnSuccess else { return false }
            held = assertion
            return true
        }
    }

    func release() {
        id.withLock { held in
            guard let assertion = held else { return }
            IOPMAssertionRelease(assertion)
            held = nil
        }
    }

    deinit { release() }
}
