import Foundation

/// The worker's op table. `hello` is built in; later tasks add ops with `registering(_:handler:)` and capabilities
/// with `probing(_:)`. Unknown op → `ok: false` "unknown op". Immutable: build it fully before `WorkerLoop.run`.
public struct WorkerOpTable: WorkerOps {
    public typealias Handler = @Sendable (WorkerRequest) async -> WorkerReply

    private let handlers: [String: Handler]
    private let probes: [CapabilityProbe]
    private let hooks: [HelloHook]
    let developerDir: LazyString
    let loader: @Sendable () -> LoadedFrameworks?
    /// The device orientation the HID ops track (`withHID`), read by `withAccessibility` to map frames.
    let orientation: OrientationCell
    /// What the worker knows about a foldable's screens (inert on a single-screen device). One per table.
    let fold: FoldState

    /// Resolves the developer directory and loads the frameworks once, on first use (`handle` primes both on a GCD
    /// thread before any op runs: `xcode-select` and `dlopen` block), then caches them for every later op.
    public init(
        resolver: @escaping @Sendable () -> String,
        loader: (@Sendable () -> LoadedFrameworks?)? = nil,
        fold: FoldState = FoldState()
    ) {
        let lazy = LazyString(resolver)
        let frameworks = Lazy<LoadedFrameworks?>(loader ?? { FrameworkLoader.load(developerDir: lazy.value) })
        self.init(developerDir: lazy, handlers: [:], probes: [], hooks: [], loader: { frameworks.value },
                  orientation: OrientationCell(), fold: fold)
    }

    public init(developerDir: String, loader: (@Sendable () -> LoadedFrameworks?)? = nil, fold: FoldState = FoldState()) {
        self.init(resolver: { developerDir }, loader: loader, fold: fold)
    }

    private init(
        developerDir: LazyString, handlers: [String: Handler], probes: [CapabilityProbe],
        hooks: [HelloHook], loader: @escaping @Sendable () -> LoadedFrameworks?, orientation: OrientationCell,
        fold: FoldState
    ) {
        self.orientation = orientation
        self.fold = fold
        self.developerDir = developerDir
        self.handlers = handlers
        self.probes = probes
        self.hooks = hooks
        self.loader = loader
    }

    public func registering(_ op: String, handler: @escaping Handler) -> WorkerOpTable {
        var next = handlers
        next[op] = handler
        return WorkerOpTable(developerDir: developerDir, handlers: next, probes: probes, hooks: hooks, loader: loader,
                             orientation: orientation, fold: fold)
    }

    public func probing(_ probe: CapabilityProbe) -> WorkerOpTable {
        WorkerOpTable(developerDir: developerDir, handlers: handlers, probes: probes + [probe], hooks: hooks, loader: loader,
                      orientation: orientation, fold: fold)
    }

    /// Async work `hello` awaits before probing (e.g. resolving something that needs a child process, off the sync
    /// probes), and result keys it adds afterwards (e.g. `reason.<capability>` text for a capability left out).
    public func hooking(
        prepare: @escaping @Sendable () async -> Void, reasons: @escaping @Sendable () -> [String: String]
    ) -> WorkerOpTable {
        WorkerOpTable(developerDir: developerDir, handlers: handlers, probes: probes,
                      hooks: hooks + [HelloHook(prepare: prepare, reasons: reasons)], loader: loader, orientation: orientation,
                      fold: fold)
    }

    public func handle(_ request: WorkerRequest) async -> WorkerReply {
        let handler = handlers[request.op]
        guard handler != nil || request.op == "hello" else { return .failure(request.id, "unknown op") }
        await prime()
        if let handler { return await handler(request) }
        return await hello(request)
    }

    /// Dev dir + frameworks resolved off the cooperative pool (cached: free after the first op).
    private func prime() async {
        if developerDir.isResolved { return }
        let developerDir = developerDir, loader = loader
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.global().async {
                _ = developerDir.value
                _ = loader()
                continuation.resume()
            }
        }
    }

    private func hello(_ request: WorkerRequest) async -> WorkerReply {
        for hook in hooks { await hook.prepare() }
        let capabilities = Capabilities.probe(loader: loader, probes: probes)
        var result = [
            "capabilities": capabilities.sorted().joined(separator: ","),
            "xcode": developerDir.value,
        ]
        for hook in hooks { result.merge(hook.reasons()) { current, _ in current } }
        return .success(request.id, result)
    }
}

struct HelloHook: Sendable {
    var prepare: @Sendable () async -> Void
    var reasons: @Sendable () -> [String: String]
}

/// A value computed once on first read (concurrent first readers wait for the one computation).
final class Lazy<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private let compute: @Sendable () -> Value
    private var cached: Value?
    private var resolved = false

    init(_ compute: @escaping @Sendable () -> Value) { self.compute = compute }

    var isResolved: Bool { lock.withLock { resolved } }

    var value: Value {
        lock.lock(); defer { lock.unlock() }
        if resolved, let cached { return cached }
        let value = compute()
        cached = value
        resolved = true
        return value
    }
}

typealias LazyString = Lazy<String>
