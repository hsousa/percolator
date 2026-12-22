import PercolatorProtocol

/// Which panel tabs show as loading (#1539): a tab's icon turns into the spinner `delay` after its model reports a load,
/// and back at once when it ends. Read per tab (`ObservedCells`), whether or not the tab is on screen: a warm model keeps
/// reporting.
@MainActor
public final class PanelLoadingTabs {
    /// A quick rerun never flashes a spinner.
    public static let delay: Duration = .milliseconds(300)

    private let shown = ObservedCells<PanelTabKey, Bool>(empty: false)
    private let clock: any Clock<Duration>
    private var waits: [PanelTabKey: Task<Void, Never>] = [:]
    /// The newest reporter per tab: a replaced model still tearing down can't end its successor's load.
    private var newest: [PanelTabKey: Int] = [:]
    private var reporters = 0

    public init(clock: any Clock<Duration> = ContinuousClock()) {
        self.clock = clock
    }

    isolated deinit {
        for wait in waits.values { wait.cancel() }
    }

    public subscript(key: PanelTabKey) -> Bool { shown[key] }

    /// Where a new model of `key` reports each change of its `isLoading`.
    func reporter(for key: PanelTabKey) -> (Bool) -> Void {
        reporters += 1
        let reporter = reporters
        newest[key] = reporter
        set(key, false)
        return { [weak self] loading in
            guard let self, newest[key] == reporter else { return }
            set(key, loading)
        }
    }

    private func set(_ key: PanelTabKey, _ loading: Bool) {
        waits.removeValue(forKey: key)?.cancel()
        guard loading else { return shown.set(key, false) }
        waits[key] = Task { [weak self, clock] in
            do { try await clock.sleep(for: Self.delay) } catch { return }
            guard let self, !Task.isCancelled else { return }
            waits[key] = nil
            shown.set(key, true)
        }
    }
}
