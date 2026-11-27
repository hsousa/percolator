import Foundation
import PercolatorProtocol
import Slots

/// The host's UI-test VM images for Settings (#1045): reads them, runs `xcslot vm image create` as the host's one setup
/// job, deletes images, and reads the marker `xcslot` leaves when a UI run takes the screen for lack of one.
actor VMImageSetup {
    static let markerInterval = Duration.seconds(10)
    /// Past `xcslot`'s own cleanup on SIGTERM (stop the clone, delete it): a SIGKILL would leave it behind.
    static let cancelGrace = Duration.seconds(120)
    /// At shutdown the job is lost anyway; the next `create` deletes what stays.
    static let stopGrace = Duration.seconds(5)
    static let statusFailure = "xcslot couldn't read the VM images"
    /// Output still unread this long after `create` exited belongs to something it left running.
    private static let drainGrace = Duration.seconds(2)

    private struct Job {
        var progress = VMImageProgress()
        var process: ManagedProcess?
        var cancelled = false
        /// The last `… failed: <why>` line's why.
        var failure: String?
        var task: Task<Void, Never>?
    }

    private let binary: URL
    private let environment: @Sendable () async -> [String: String]
    private let images: XcslotVMImages
    private let sink: @Sendable (VMImageState) async -> Void
    /// The images may have changed: whoever else lists them (`disk.usage`'s cache) forgets them.
    private let changed: @Sendable () async -> Void
    private let clock: any Clock<Duration>
    private var known = VMImageState()
    private var job: Job?
    /// Why the last setup or delete failed; cleared by the next one.
    private var operationFailure: String?
    private var readFailure: String?
    /// The newest read applied: an older one finishing later never overwrites it.
    private var reads = 0
    private var applied = 0
    private var publishing: Task<Void, Never>?
    private var poll: Task<Void, Never>?
    private var stopped = false

    init(
        binary: URL, environment: @escaping @Sendable () async -> [String: String],
        publish: @escaping @Sendable (VMImageState) async -> Void, changed: @escaping @Sendable () async -> Void = {},
        clock: any Clock<Duration> = ContinuousClock(),
        runner: any CommandRunning = ProcessRunner()
    ) {
        self.binary = binary
        self.environment = environment
        images = XcslotVMImages(binary: binary, environment: environment, runner: runner)
        sink = publish
        self.changed = changed
        self.clock = clock
    }

    /// Starts watching the screen-run marker. Returns at once.
    func start() {
        guard poll == nil, !stopped else { return }
        poll = Task { [clock, weak self] in
            while !Task.isCancelled {
                guard await self?.readMarker() != nil, (try? await clock.sleep(for: Self.markerInterval)) != nil else { return }
            }
        }
    }

    /// Reads the images now.
    func status() async -> VMImageState {
        await read()
        await readMarker()
        return state
    }

    /// Starts `create` unless it runs already.
    func setUp() async -> VMImageState {
        guard job == nil, !stopped else { return state }
        // Before any await: a second caller finds it.
        job = Job()
        operationFailure = nil
        job?.task = Task { await self.run() }
        await publish()
        return state
    }

    /// Asks the running `create` to stop; it ends once `xcslot` has cleaned up.
    func cancel() async -> VMImageState {
        guard job != nil, job?.cancelled == false else { return state }
        job?.cancelled = true
        job?.progress = VMImageProgress(step: "cancelling")
        if let process = job?.process {
            Task { await process.terminate(grace: Self.cancelGrace) }
        }
        await publish()
        return state
    }

    func delete(build: String) async throws -> VMImageState {
        // It becomes an argument: never an option or a path.
        guard VMImagePlan.isBuild(build) else { throw ProtocolError(code: .invalidRequest, message: "Not an Xcode build") }
        operationFailure = nil
        let reason = await images.delete(build: build)
        if reason == nil { await changed() }
        await read()
        operationFailure = reason
        await publish()
        return state
    }

    func stop() async {
        stopped = true
        poll?.cancel()
        poll = nil
        let task = job?.task
        job?.cancelled = true
        if let process = job?.process { await process.terminate(grace: Self.stopGrace) }
        await task?.value
        await publishing?.value
    }

    private var state: VMImageState {
        var state = known
        state.setup = job?.progress
        state.failure = operationFailure ?? readFailure
        return state
    }

    /// In call order, whatever the actor interleaves.
    private func publish() async {
        let previous = publishing
        let value = state
        let task = Task { [sink] in
            await previous?.value
            await sink(value)
        }
        publishing = task
        await task.value
    }

    private func read() async {
        reads += 1
        let ticket = reads
        let status = await images.status()
        guard ticket > applied else { return }
        applied = ticket
        known.tart = status?.tart
        known.currentBuild = status?.currentBuild
        known.images = status.map { status in
            status.images.map { VMImage(build: $0.build, name: $0.name, sizeBytes: $0.sizeBytes) }
        }
        readFailure = status == nil ? Self.statusFailure : nil
        await publish()
    }

    /// Always true: the poll stops only with `self` or its task.
    @discardableResult
    private func readMarker() async -> Bool {
        let marker = SlotStore.defaultRoot(environment: await environment()).appending(path: VMImagePlan.screenRunMarker)
        let date = await BlockingIO.runToCompletion {
            (try? FileManager.default.attributesOfItem(atPath: marker.path))?[.modificationDate] as? Date
        }
        // A deleted marker keeps what it said.
        if let date, date != known.screenRunAt {
            known.screenRunAt = date
            await publish()
        }
        return true
    }

    private func run() async {
        var environment = await environment()
        // A job of the daemon's is nobody's ticket: it queues for its own VM seat.
        environment["XCSLOT_TICKET"] = nil
        environment["XCSLOT_HELD"] = nil
        var status: Termination?
        if job?.cancelled == false {
            do {
                let process = try ManagedProcess.launch(ProcessConfiguration(
                    // Progress is on stderr, Tart's percentages on stdout: one stream.
                    executable: URL(filePath: "/bin/sh"),
                    arguments: ["-c", #"exec "$0" "$@" 2>&1"#, binary.path, "vm", "image", "create"],
                    environment: environment, currentDirectory: URL(filePath: "/")
                ))
                job?.process = process
                process.closeInput()
                let reader = Task {
                    for await output in process.output {
                        if case .line(let line) = output { await self.read(line: String(decoding: line, as: UTF8.self)) }
                    }
                }
                status = await process.waitForExit()
                let deadline = Task { [clock] in
                    guard (try? await clock.sleep(for: Self.drainGrace)) != nil else { return }
                    reader.cancel()
                }
                await reader.value
                deadline.cancel()
            } catch {
                job?.failure = "xcslot couldn't be started"
            }
        }
        let ended = job
        if ended?.cancelled == false, status != .exited(0) {
            operationFailure = ended?.failure ?? Self.reason(status)
        }
        // Before the job goes: the state never says "no image, not setting up" in between.
        if !stopped {
            await changed()
            await read()
        }
        job = nil
        await publish()
    }

    private func read(line: String) async {
        guard var current = job, !current.cancelled else { return }
        VMImageOutput.read(line, progress: &current.progress, failure: &current.failure)
        let changed = current.progress != job?.progress
        job = current
        if changed { await publish() }
    }

    private static func reason(_ status: Termination?) -> String? {
        switch status {
        // `xcslot`'s "gave up waiting".
        case .exited(75): "Gave up waiting for a free VM"
        case .exited(let code): "xcslot exited with status \(code)"
        case .signaled(let signal): "xcslot was killed by signal \(signal)"
        case nil: nil
        }
    }
}

/// What a line of `xcslot vm image create`'s output says: its own `xcslot:` lines name the step (or why it failed), and
/// `tart pull` prints bare percentages.
enum VMImageOutput {
    static let maxStep = 200

    static func read(_ line: String, progress: inout VMImageProgress, failure: inout String?) {
        let text = line.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasSuffix("%"), let percent = Int(text.dropLast()), (0...100).contains(percent) {
            progress.percent = percent
            return
        }
        guard text.hasPrefix("xcslot: ") else { return }
        var message = text.dropFirst("xcslot: ".count)
        if message.hasPrefix("vm image"), let range = message.range(of: " failed: ") {
            failure = String(message[range.upperBound...].prefix(maxStep))
            return
        }
        if message.hasPrefix("vm image: ") { message = message.dropFirst("vm image: ".count) }
        progress = VMImageProgress(step: String(message.prefix(maxStep)))
    }
}
