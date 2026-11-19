import Foundation

/// Lets the main run loop run for `seconds` (display cycle, layout, timers, main-queue work) by suspending, never by
/// spinning it: a nested `RunLoop.main.run(until:)` holds the main actor while it waits, and no other main-actor job runs
/// meanwhile, so hosted tests spinning it starved every other main-actor test of a full run past its time limit (#452).
/// Returns at once once the test is cancelled; loops around it check `Task.isCancelled` to end.
@MainActor func runMainLoop(for seconds: TimeInterval) async {
    try? await Task.sleep(for: .seconds(seconds))
}

/// How many runs of the main run loop start while `body` runs: each is a nested event loop (e.g. `NSButton.performClick`
/// waiting out its flash, #825). Such a wait leaves HIToolbox blocks that stop the main run loop's innermost run; run
/// once the nested one is gone, they stop the async `main`'s own run, and the test process exits 0 mid-run.
@MainActor func nestedRunLoopEntries(during body: () -> Void) -> Int {
    final class Count: @unchecked Sendable { var value = 0 }
    let count = Count()
    let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.entry.rawValue, true, 0) { _, _ in count.value += 1 }
    let modes = [CFRunLoopMode.commonModes, .defaultMode, CFRunLoopMode("NSEventTrackingRunLoopMode" as CFString),
                 CFRunLoopMode("NSModalPanelRunLoopMode" as CFString)]
    for mode in modes { CFRunLoopAddObserver(CFRunLoopGetMain(), observer, mode) }
    defer { for mode in modes { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, mode) } }
    body()
    return count.value
}

/// Whether `seen` holds at some pass of the main run loop within `window` seconds, spun in `step`-second passes while
/// holding the main actor. Only for catching a transient (an animation in flight) that a suspension could sleep through
/// on a loaded run; keep `window` well under a second (it starves other main-actor tests while it runs). Never a wait
/// for a state: use `waitUntil`.
@MainActor func sampleWhileSpinning(window: TimeInterval, step: TimeInterval = 0.005, _ seen: () -> Bool) -> Bool {
    let end = Date().addingTimeInterval(window)
    while Date() < end {
        RunLoop.main.run(until: Date().addingTimeInterval(step))
        if seen() { return true }
    }
    return false
}
