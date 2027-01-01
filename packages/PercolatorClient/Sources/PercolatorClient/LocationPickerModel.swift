import Foundation
import Observation
import PercolatorProtocol

/// Chooses the folder a cloned or new project is made in (#1725): the host's folder browser plus a path that can be typed.
/// The daemon says where the project would go and whether it can (`host.checkDestination`); nothing is created here.
@MainActor @Observable
public final class LocationPickerModel: Identifiable {
    /// (parent, name, opened) -> `DaemonStore.checkDestination`.
    public typealias Check = @Sendable (String, String?, String?) async throws -> HostDestination

    public let browser: HostBrowserModel
    /// The project's folder name; nil while the form has none.
    public let name: String?
    /// The host's name, and whether it is This Mac (its privacy pane can be opened).
    public let hostName: String
    public let isLocal: Bool
    /// The parent folder's path as the field shows it. Typing another one wins until the browser moves.
    public var pathText = "" {
        didSet {
            guard pathText != oldValue, !isFillingIn else { return }
            isTyped = true
            typedDuringLoad = browser.loadID
            scheduleCheck()
        }
    }
    /// The daemon's answer for the path now; nil while it is being asked.
    public private(set) var destination: HostDestination?
    public private(set) var error: (any Error)?

    /// Takes the chosen parent folder (`ProjectPlacement.choose(location:)`); the host then goes back to the form.
    @ObservationIgnored public var onChosen: (@MainActor (String) -> Void)?

    @ObservationIgnored private let check: Check
    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private let debounce: Duration
    @ObservationIgnored private let opening: String?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var isFillingIn = false
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var checkID = 0
    private var isTyped = false
    private var typedDuringLoad = 0
    private var isOpening = false

    /// `location`: where the form stands now (the picker opens there); it may not exist yet.
    public init(
        location: String?, name: String?, hostName: String, isLocal: Bool, browse: @escaping HostBrowserModel.Browse, check: @escaping Check,
        clock: any Clock<Duration> = ContinuousClock(), debounce: Duration = .milliseconds(200)
    ) {
        browser = HostBrowserModel(browse: browse)
        opening = location
        self.name = name.flatMap { $0.isEmpty ? nil : $0 }
        self.hostName = hostName
        self.isLocal = isLocal
        self.check = check
        self.clock = clock
        self.debounce = debounce
        browser.onChange = { [weak self] in self?.browserMoved() }
    }

    isolated deinit { pending?.cancel() }

    /// Opens the browser at the form's location, once. One that doesn't exist yet (typed before) stays in the field, over
    /// the daemon's starting folder.
    public func start() async {
        guard !started else { return }
        started = true
        // Its own task: a push that makes the view disappear for a moment cancels the view's, and nothing would load again.
        await Task { await open() }.value
    }

    private func open() async {
        isOpening = true
        defer { isOpening = false }
        await browser.start(at: opening)
        guard let opening, (browser.error as? ProtocolError)?.code == .notFound else { return }
        await browser.start()
        // A path typed meanwhile stays.
        guard !isTyped else { return }
        pathText = HostBrowserModel.displayPath(opening, home: browser.directory?.home ?? "")
    }

    /// The parent folder as typed or browsed to, for the daemon.
    private var parent: String? {
        guard isTyped else { return browser.parentFolder }
        let typed = pathText.trimmingCharacters(in: .whitespacesAndNewlines)
        return typed.isEmpty ? nil : typed
    }

    /// The typed path stands although a folder is on its way: it was typed after that folder was asked for.
    private var typedPathStands: Bool { isTyped && (isOpening || typedDuringLoad == browser.loadID) }

    /// Another folder is about to show: `destination` is still the one before's.
    private var isMoving: Bool { browser.isLoading && !typedPathStands }

    /// ↵ and Choose are offered: the daemon said this parent will do, or looks once it is chosen.
    public var canChoose: Bool { !isMoving && (destination?.isAvailable == true || destination?.state == .unchecked) }

    /// The project's path as it would be, `~` for the host's home.
    public var resultPath: String? {
        destination.map { HostBrowserModel.displayPath($0.path, home: $0.home) }
    }

    /// What the daemon warns about for a project there (#544).
    public var risk: FolderRisk? { error == nil ? destination?.risk : nil }

    /// Hands the parent folder over, after asking the daemon if its answer isn't in yet. False: refused, or nothing chosen.
    /// `leave` runs first, so a form that comes back has its values before `onChosen` changes one.
    @discardableResult public func choose(leave: @MainActor () -> Void = {}) async -> Bool {
        guard !isMoving else { return false }
        if destination == nil || destination?.state == .unchecked {
            // Its turn is now: a later check would drop this one's answer.
            pending?.cancel()
            await checkNow(confirming: true)
        }
        guard !isMoving, let destination, destination.isAvailable else { return false }
        leave()
        onChosen?(destination.parent)
        return true
    }

    private func browserMoved() {
        // A folder that was already on its way when the person typed doesn't take their path away.
        if browser.isLoading, typedPathStands { return }
        isTyped = false
        isFillingIn = true
        pathText = browser.parentFolder.map { HostBrowserModel.displayPath($0, home: browser.directory?.home ?? "") } ?? ""
        isFillingIn = false
        scheduleCheck()
    }

    /// Asks once the path settles; the answer for the one before goes at once.
    private func scheduleCheck() {
        pending?.cancel()
        checkID += 1
        destination = nil
        error = nil
        guard parent != nil else { return }
        let clock = clock, debounce = debounce
        pending = Task { [weak self] in
            do { try await clock.sleep(for: debounce) } catch { return }
            await self?.checkNow()
        }
    }

    private func checkNow(confirming: Bool = false) async {
        guard let parent else { return }
        checkID += 1
        let id = checkID
        do {
            let answer = try await check(parent, name, confirming ? parent : browser.directory?.path)
            guard id == checkID else { return }
            destination = answer
            error = nil
        } catch {
            guard id == checkID, !(error is CancellationError) else { return }
            self.error = error
        }
    }
}
