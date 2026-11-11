import Dispatch

/// Suspends for `duration` even when the task is cancelled. Only for fakes standing in for work that ignores cancellation
/// (a deaf transport, a gate the code under test passes): a loop around a `try? await Task.sleep` would instead return
/// at once on every pass once cancelled and spin the cooperative pool (#480, `CancellableWaitGuardTests`).
func pauseIgnoringCancellation(for duration: Duration) async {
    let (seconds, attoseconds) = duration.components
    let nanoseconds = Int(seconds) * 1_000_000_000 + Int(attoseconds / 1_000_000_000)
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        DispatchQueue.global().asyncAfter(deadline: .now() + .nanoseconds(nanoseconds)) { continuation.resume() }
    }
}
