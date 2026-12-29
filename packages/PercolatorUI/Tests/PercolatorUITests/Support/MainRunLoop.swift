#if os(macOS)
import AppKit
#endif
import Foundation
import Synchronization

/// Lets the main run loop run for `seconds` (display cycle, layout, timers, main-queue work) by suspending, never by
/// spinning it: a nested `RunLoop.main.run(until:)` holds the main actor while it waits, and no other main-actor job runs
/// meanwhile, so hosted tests spinning it starved every other main-actor test of a full run past its time limit (#452).
/// Returns at once once the test is cancelled; loops around it check `Task.isCancelled` to end.
///
/// A strict timer, not `Task.sleep`: a run started by an agent has utility QoS, where the system coalesces ordinary
/// timers and a 30 ms sleep took ~140 ms, so a transcript test's ~75 settle passes were nearly all oversleep (#1543).
///
/// One main-actor turn per wait, as in a full run dozens of hosted tests queue for each turn.
@MainActor func runMainLoop(for seconds: TimeInterval) async {
    guard seconds > 0 else { return await Task.yield() }
    let wait = StrictWait()
    await withTaskCancellationHandler {
        await withCheckedContinuation { wait.start($0, seconds: seconds) }
    } onCancel: {
        wait.finish()
    }
}

/// Resumes its continuation once: when its strict timer fires, or when the test is cancelled.
private final class StrictWait: Sendable {
    /// Its own queue, so its own thread: neither a busy main queue nor a full global pool (#1532) holds a timer back.
    private static let timers = DispatchQueue(label: "runMainLoop.timers", qos: .userInteractive)

    private struct State {
        var continuation: CheckedContinuation<Void, Never>?
        var timer: (any DispatchSourceTimer)?
        var isDone = false
    }

    private let state = Mutex(State())

    func start(_ continuation: CheckedContinuation<Void, Never>, seconds: TimeInterval) {
        let timer = DispatchSource.makeTimerSource(flags: .strict, queue: Self.timers)
        timer.schedule(deadline: .now() + seconds, leeway: .nanoseconds(0))
        // Holds itself until it fires or is cancelled.
        timer.setEventHandler { self.finish() }
        timer.activate()
        let cancelledAlready = state.withLock { state in
            guard !state.isDone else { return true }
            state.continuation = continuation
            state.timer = timer
            return false
        }
        if cancelledAlready {
            timer.cancel()
            continuation.resume()
        }
    }

    func finish() {
        let (continuation, timer) = state.withLock { state in
            defer { state = State(isDone: true) }
            return (state.continuation, state.timer)
        }
        timer?.cancel()
        continuation?.resume()
    }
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

#if os(macOS)
/// A click on a native view that tracks the mouse itself (a table): it takes the up from the event queue, so that must be
/// posted before the down. `postEvent` stops the main run loop's innermost run: a nested one here (which that ends at
/// once), else the async `main`'s own ends and the test process exits 0 mid-run.
@MainActor func sendTrackedClick(down: NSEvent, up: NSEvent, to window: NSWindow) {
    CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue) {
        MainActor.assumeIsolated {
            NSApp.postEvent(up, atStart: false)
            window.sendEvent(down)
            window.sendEvent(up)
        }
    }
    CFRunLoopRunInMode(.defaultMode, 0.2, false)
}
#endif
