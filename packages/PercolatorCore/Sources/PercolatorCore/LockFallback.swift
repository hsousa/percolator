import Dispatch

/// Shared by the hubs' `onTermination` handlers. A stream's termination can fire while a publisher holds the
/// hub lock and is itself blocked on that same continuation (yield vs. termination); blocking on the lock
/// there would deadlock. So: try the lock without waiting, and if it's busy move the work to a background
/// queue, where blocking is harmless because the publisher will finish and release the lock.
enum LockFallback {
    static func run(_ attempt: () -> Void?, orElse fallback: @escaping @Sendable () -> Void) {
        if attempt() == nil {
            DispatchQueue.global().async(execute: fallback)
        }
    }
}
