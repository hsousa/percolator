import Foundation
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorCore

/// The daemon's UI-test VM image setup (#1045), over a fake `xcslot`.
@Suite(.timeLimit(.minutes(1))) struct VMImageSetupTests {
    /// Behaviour from files in `$VM_DIR`; `create` ends on `go` or `fail`, and gives up after 30 s by itself.
    private static let script = """
        #!/bin/sh
        d="$VM_DIR"
        case "$3" in
        status) [ -f "$d/status-exit" ] && exit 1; cat "$d/status.json" ;;
        delete)
            echo "$4" >> "$d/deletes"
            if [ -f "$d/in-use" ]; then echo "xcslot: vm image delete failed: image $4 is in use" >&2; exit 1; fi
            cp "$d/after.json" "$d/status.json" ;;
        create|update)
            trap 'echo term >> "$d/signals"; exit 143' TERM
            echo run >> "$d/creates"
            echo "$*" >> "$d/args"
            if [ -f "$d/no-source" ]; then
                case " $* " in
                *" --source "*) ;;
                *) cat "$d/no-source"; echo
                   echo "xcslot: vm image $3 failed: no registry image of Xcode 27.3 (27D5) (tags: 27): pass --source" >&2
                   exit 1 ;;
                esac
            fi
            [ -f "$d/exit" ] && exit "$(cat "$d/exit")"
            [ -f "$d/crash" ] && kill -9 $$
            if [ -f "$d/orphan" ]; then
                sleep 20 &
                echo $! > "$d/orphan"
                cp "$d/after.json" "$d/status.json"; exit 0
            fi
            echo "xcslot: waiting for vm (2/2 used, 1st in line)" >&2
            while [ ! -f "$d/seat" ] && [ ! -f "$d/go" ] && [ ! -f "$d/fail" ]; do sleep 0.02; done
            echo "xcslot: vm image: pulling ghcr.io/x (about 60 GB)" >&2
            echo "pulling disk..."
            echo "40%"
            n=0
            while [ $n -lt 1500 ]; do
                if [ -f "$d/go" ]; then cp "$d/after.json" "$d/status.json"; exit 0; fi
                if [ -f "$d/fail" ]; then echo "xcslot: vm image pull failed: tart exited 1" >&2; exit 1; fi
                n=$((n+1)); sleep 0.02
            done
            exit 1 ;;
        esac
        """

    final class Published: Sendable {
        private let states = Mutex<[VMImageState]>([])
        var all: [VMImageState] { states.withLock { $0 } }
        var last: VMImageState? { all.last }
        func add(_ state: VMImageState) { states.withLock { $0.append(state) } }
    }

    /// `status` answers held until released; `create` is the fake's, so only the reads go through here.
    final class HeldStatus: CommandRunning {
        private let state = Mutex<(held: [CheckedContinuation<String, Never>], asked: Int)>(([], 0))
        var asked: Int { state.withLock { $0.asked } }

        func release(_ index: Int, _ json: String) { state.withLock { $0.held[index] }.resume(returning: json) }

        func run(
            _ executable: URL, arguments: [String], currentDirectory: URL?, environment: [String: String]?, timeout: Duration?
        ) async throws -> CommandResult {
            guard arguments.contains("status") else { return CommandResult(status: 0, stdout: "", stderr: "") }
            let json = await withCheckedContinuation { continuation in
                state.withLock {
                    $0.held.append(continuation)
                    $0.asked += 1
                }
            }
            return CommandResult(status: 0, stdout: json, stderr: "")
        }
    }

    final class Counter: Sendable {
        private let count = Mutex(0)
        var value: Int { count.withLock { $0 } }
        func add() { count.withLock { $0 += 1 } }
    }

    struct Fixture {
        let temp: TempDir
        let setup: VMImageSetup
        let published = Published()
        let clock = ManualClock()
        /// Times the daemon's other views of the images were to be dropped.
        let counter: Counter
        var drops: Int { counter.value }

        init(
            status: String = Fixture.noImage, extra: [String: String] = [:], runner: any CommandRunning = ProcessRunner(),
            gate: ReleaseGate? = nil
        ) throws {
            temp = try TempDir()
            let binary = temp.url.appending(path: "xcslot")
            try FakeExecutable.install(VMImageSetupTests.script, at: binary)
            let environment = [
                "PATH": "/usr/bin:/bin", "VM_DIR": temp.url.path, "XCSLOT_HOME": temp.url.appending(path: "home").path,
            ].merging(extra) { _, new in new }
            let published = published
            let counter = Counter()
            self.counter = counter
            setup = VMImageSetup(
                binary: binary,
                environment: {
                    await gate?.hold()
                    return environment
                },
                publish: { published.add($0) }, changed: { counter.add() },
                clock: clock, runner: runner
            )
            try write("status.json", status)
            try write("after.json", Self.ready)
        }

        static let noImage = #"{"tart":true,"images":[],"current":false,"currentBuild":"27A1"}"#
        static let ready = #"{"tart":true,"images":[{"name":"xcslot-golden-27A1","build":"27A1","sizeBytes":85,"new":1}],"#
            + #""current":true,"currentBuild":"27A1"}"#
        static let image = VMImage(build: "27A1", name: "xcslot-golden-27A1", sizeBytes: 85)

        var marker: URL { temp.url.appending(path: "home/v1/vm-screen-run") }
        func write(_ name: String, _ text: String = "") throws {
            try Data(text.utf8).write(to: temp.url.appending(path: name), options: .atomic)
        }
        func lines(_ name: String) -> [String] {
            let text = (try? String(contentsOf: temp.url.appending(path: name), encoding: .utf8)) ?? ""
            return text.split(separator: "\n").map(String.init)
        }
        func end() async {
            await setup.stop()
            temp.remove()
        }
    }

    @Test func statusReadsWhatXcslotSays() async throws {
        let fixture = try Fixture(status: Fixture.ready)
        let state = await fixture.setup.status()
        #expect(state == VMImageState(tart: true, images: [Fixture.image], currentBuild: "27A1"))
        #expect(fixture.published.last == state)
        await fixture.end()
    }

    @Test(arguments: [
        #"{"tart":false,"tartVersion":null,"images":[],"current":false}"#,
        #"{"tart":false,"images":[],"current":false,"currentBuild":null,"later":{}}"#,
    ])
    func statusWithoutTart(json: String) async throws {
        let fixture = try Fixture(status: json)
        #expect(await fixture.setup.status() == VMImageState(tart: false, images: [], currentBuild: nil))
        await fixture.end()
    }

    @Test(arguments: ["", "not json", #"{"tart":"yes"}"#])
    func anUnreadableStatusIsNotKnown(json: String) async throws {
        let fixture = try Fixture(status: json)
        let state = await fixture.setup.status()
        #expect(state.tart == nil && state.images == nil)
        #expect(state.failure == VMImageSetup.statusFailure)
        try fixture.write("status.json", Fixture.noImage)
        #expect(await fixture.setup.status().failure == nil)
        await fixture.end()
    }

    @Test func setUpRunsCreateReportsProgressAndEndsReady() async throws {
        let fixture = try Fixture()
        _ = await fixture.setup.status()
        let started = try await fixture.setup.setUp()
        #expect(started.setup != nil && started.images == [])
        #expect(await waitFor { fixture.published.last?.setup?.step?.hasPrefix("waiting for vm") == true })
        try fixture.write("seat")
        #expect(await waitFor {
            fixture.published.last?.setup == VMImageProgress(step: "pulling ghcr.io/x (about 60 GB)", percent: 40)
        })
        // A status read keeps the running job.
        #expect(await fixture.setup.status().setup?.percent == 40)
        try fixture.write("go")
        #expect(await waitFor { fixture.published.last?.setup == nil })
        #expect(fixture.published.last == VMImageState(tart: true, images: [Fixture.image], currentBuild: "27A1"))
        await fixture.end()
    }

    @Test func aSecondSetUpJoinsTheRunningOne() async throws {
        let fixture = try Fixture()
        async let first = try fixture.setup.setUp()
        async let second = try fixture.setup.setUp()
        _ = try await (first, second)
        #expect(await waitFor { !fixture.lines("creates").isEmpty })
        _ = try await fixture.setup.setUp()
        try fixture.write("go")
        #expect(await waitFor { fixture.published.last?.setup == nil })
        #expect(fixture.lines("creates") == ["run"])
        await fixture.end()
    }

    @Test func aFailedSetUpKeepsItsReasonUntilTheNext() async throws {
        let fixture = try Fixture()
        _ = try await fixture.setup.setUp()
        try fixture.write("fail")
        #expect(await waitFor { fixture.published.last?.setup == nil && fixture.published.last?.failure != nil })
        #expect(fixture.published.last?.failure == "tart exited 1")
        #expect(await fixture.setup.status().failure == "tart exited 1")
        try FileManager.default.removeItem(at: fixture.temp.url.appending(path: "fail"))
        #expect(try await fixture.setup.setUp().failure == nil)
        await fixture.end()
    }

    @Test(arguments: [
        ("exit", "75", "Gave up waiting for a free VM"), ("exit", "3", "xcslot exited with status 3"),
        ("crash", "", "xcslot was killed by signal 9"),
    ])
    func aSetUpThatSaysNothingIsToldByItsExit(file: String, text: String, reason: String) async throws {
        let fixture = try Fixture()
        try fixture.write(file, text)
        _ = try await fixture.setup.setUp()
        #expect(await waitFor { fixture.published.last?.setup == nil })
        #expect(fixture.published.last?.failure == reason)
        await fixture.end()
    }

    @Test func aSetUpThatCannotStartSaysSo() async throws {
        // Past ARG_MAX: the spawn fails.
        let fixture = try Fixture(extra: ["HUGE": String(repeating: "x", count: 4_000_000)])
        _ = try await fixture.setup.setUp()
        #expect(await waitFor { fixture.published.last?.setup == nil })
        #expect(fixture.published.last?.failure == "xcslot couldn't be started")
        await fixture.end()
    }

    @Test func somethingLeftHoldingTheOutputNeverKeepsTheJobRunning() async throws {
        let fixture = try Fixture()
        try fixture.write("orphan")
        _ = try await fixture.setup.setUp()
        // The drain deadline, armed once `create` exited.
        await fixture.clock.waitForSleepers(1)
        fixture.clock.advance(by: .seconds(2))
        #expect(await waitFor { fixture.published.last?.setup == nil })
        #expect(fixture.published.last?.images == [Fixture.image])
        #expect(fixture.published.last?.failure == nil)
        if let pid = fixture.lines("orphan").first.flatMap({ pid_t($0) }) { kill(pid, SIGKILL) }
        await fixture.end()
    }

    @Test(arguments: [
        ("xcslot: waiting for vm (2/2 used)", VMImageProgress(step: "waiting for vm (2/2 used)"), String?.none),
        ("xcslot: vm image: booting x.tmp", VMImageProgress(step: "booting x.tmp"), nil),
        ("  70% ", VMImageProgress(step: "before", percent: 70), nil),
        ("170%", VMImageProgress(step: "before", percent: 5), nil),
        ("done 10%", VMImageProgress(step: "before", percent: 5), nil),
        ("brew says hello", VMImageProgress(step: "before", percent: 5), nil),
        ("xcslot: vm image space failed: needs 150 GB", VMImageProgress(step: "before", percent: 5), "needs 150 GB"),
    ])
    func outputLines(line: String, expected: VMImageProgress, reason: String?) {
        var progress = VMImageProgress(step: "before", percent: 5)
        var failure: String?
        VMImageOutput.read(line, progress: &progress, failure: &failure)
        #expect(progress == expected && failure == reason)
    }

    @Test func cancelTerminatesCreateWithoutAFailure() async throws {
        let fixture = try Fixture()
        _ = try await fixture.setup.setUp()
        #expect(await waitFor { !fixture.lines("creates").isEmpty })
        _ = await fixture.setup.cancel()
        #expect(await waitFor { fixture.published.last?.setup == nil })
        #expect(fixture.published.last?.failure == nil)
        #expect(fixture.lines("signals") == ["term"])
        await fixture.end()
    }

    @Test func cancelBeforeTheProcessStartsNeverStartsIt() async throws {
        // The job, registered by `setUp()`, waits here for its environment: the last thing before its process starts.
        let gate = ReleaseGate()
        let fixture = try Fixture(gate: gate)
        #expect(try await fixture.setup.setUp().setup != nil)
        #expect(await waitFor { gate.entered == 1 })
        #expect(await fixture.setup.cancel().setup?.step == "cancelling")
        gate.open()
        #expect(await waitFor { fixture.published.last?.setup == nil })
        #expect(fixture.lines("creates").isEmpty)
        #expect(fixture.published.last?.failure == nil)
        await fixture.end()
    }

    @Test func cancelWithoutAJobChangesNothing() async throws {
        let fixture = try Fixture()
        #expect(await fixture.setup.cancel().setup == nil)
        await fixture.end()
    }

    @Test func stoppingEndsTheJobAndStartsNoOther() async throws {
        let fixture = try Fixture()
        _ = try await fixture.setup.setUp()
        #expect(await waitFor { !fixture.lines("creates").isEmpty })
        await fixture.setup.stop()
        #expect(fixture.lines("signals") == ["term"])
        #expect(try await fixture.setup.setUp().setup == nil)
        #expect(fixture.lines("creates") == ["run"])
        await fixture.end()
    }

    @Test func deleteRemovesTheImage() async throws {
        let fixture = try Fixture(status: Fixture.ready)
        try fixture.write("after.json", Fixture.noImage)
        let state = try await fixture.setup.delete(build: "27A1")
        #expect(state.images == [] && state.failure == nil)
        #expect(fixture.lines("deletes") == ["27A1"])
        await fixture.end()
    }

    @Test func aRefusedDeleteSaysWhy() async throws {
        let fixture = try Fixture(status: Fixture.ready)
        try fixture.write("in-use")
        let state = try await fixture.setup.delete(build: "27A1")
        #expect(state.failure == "image 27A1 is in use")
        #expect(state.images == [Fixture.image])
        await fixture.end()
    }

    @Test func aDeleteAndAFinishedSetUpDropOtherViewsOfTheImages() async throws {
        let fixture = try Fixture(status: Fixture.ready)
        _ = try await fixture.setup.delete(build: "27A1")
        #expect(fixture.drops == 1)
        _ = try await fixture.setup.setUp()
        try fixture.write("go")
        #expect(await waitFor { fixture.published.last?.setup == nil })
        #expect(fixture.drops == 2)
        try fixture.write("in-use")
        _ = try await fixture.setup.delete(build: "27A1")
        #expect(fixture.drops == 2, "a refused delete changed nothing")
        await fixture.end()
    }

    /// The setup's last read is slow; a delete reads meanwhile: the older answer never brings the image back.
    @Test func anOlderReadNeverUndoesANewerOne() async throws {
        let runner = HeldStatus()
        let fixture = try Fixture(runner: runner)
        try fixture.write("go")
        _ = try await fixture.setup.setUp()
        #expect(await waitFor { runner.asked == 1 })
        let deleted = Task { try await fixture.setup.delete(build: "27A1") }
        #expect(await waitFor { runner.asked == 2 })
        runner.release(1, Fixture.noImage)
        _ = try await deleted.value
        runner.release(0, Fixture.ready)
        #expect(await waitFor { fixture.published.last?.setup == nil })
        #expect(fixture.published.last?.images == [])
        await fixture.end()
    }

    @Test(arguments: ["", "--all", "../x", "27A1 x"])
    func deleteRefusesWhatIsNotABuild(build: String) async throws {
        let fixture = try Fixture()
        await #expect(throws: ProtocolError.self) { try await fixture.setup.delete(build: build) }
        #expect(fixture.lines("deletes").isEmpty)
        await fixture.end()
    }

    @Test func aScreenRunIsPublishedOnceWithoutRunningXcslot() async throws {
        let fixture = try Fixture()
        let date = Date(timeIntervalSince1970: 1_000)
        await fixture.setup.screenRan(at: date)
        await fixture.setup.screenRan(at: date)
        #expect(fixture.published.all.map(\.screenRunAt) == [date])
        #expect(fixture.published.last?.tart == nil, "a screen run never runs xcslot")
        #expect(await fixture.setup.status().screenRunAt == date, "a read keeps it")
        let later = Date(timeIntervalSince1970: 2_000)
        await fixture.setup.screenRan(at: later)
        #expect(fixture.published.last?.screenRunAt == later)
        await fixture.setup.stop()
        let published = fixture.published.all.count
        await fixture.setup.screenRan(at: Date(timeIntervalSince1970: 3_000))
        #expect(fixture.published.all.count == published, "nothing after stop")
        await fixture.end()
    }

    // Per installed Xcode (#1067, ADR 0031)

    static let noSource = #"{"api":1,"kind":"vmImageSource","xcodeVersion":"27.3","xcodeBuild":"27D5","beta":false,"tag":"27.3","#
        + #""repository":"ghcr.io/c/x","tags":["27","27.1"],"hint":"pass --source <ref>"}"#

    @Test func setUpAsksForTheActiveXcodeByDefault() async throws {
        let fixture = try Fixture()
        try fixture.write("go")
        _ = try await fixture.setup.setUp()
        #expect(await waitFor { fixture.published.last?.setup == nil })
        #expect(fixture.lines("args") == ["vm image create --json --api 1"])
        await fixture.end()
    }

    @Test func setUpPassesTheXcodeTheSourceAndTheVerb() async throws {
        let fixture = try Fixture()
        let started = try await fixture.setup.setUp(VMImageSetupParams(xcode: "27D5", source: "ghcr.io/c/x:27.1", update: true))
        #expect(started.setup?.xcode == "27D5")
        #expect(await waitFor { !fixture.lines("args").isEmpty })
        #expect(fixture.lines("args") == ["vm image update --xcode 27D5 --source ghcr.io/c/x:27.1 --json --api 1"])
        #expect(await waitFor { fixture.published.last?.setup?.step?.hasPrefix("waiting") == true })
        #expect(fixture.published.last?.setup?.xcode == "27D5", "a step keeps the Xcode")
        try fixture.write("go")
        #expect(await waitFor { fixture.published.last?.setup == nil })
        await fixture.end()
    }

    @Test func aFailedPreCheckAsksForASourceAndARetryWithOneClearsIt() async throws {
        let fixture = try Fixture()
        try fixture.write("no-source", Self.noSource)
        _ = try await fixture.setup.setUp(VMImageSetupParams(xcode: "27D5"))
        #expect(await waitFor { fixture.published.last?.setup == nil })
        let needed = VMImageSourceNeeded(
            xcode: "27D5", xcodeVersion: "27.3", xcodeBuild: "27D5", tag: "27.3", repository: "ghcr.io/c/x", tags: ["27", "27.1"])
        #expect(fixture.published.last?.sourceNeeded == needed)
        #expect(fixture.published.last?.failure == nil, "the source row says why")
        #expect(await fixture.setup.status().sourceNeeded == needed, "a read keeps it")
        let retried = try await fixture.setup.setUp(VMImageSetupParams(xcode: "27D5", source: needed.source(tag: "27.1")))
        #expect(retried.sourceNeeded == nil)
        try fixture.write("go")
        #expect(await waitFor { fixture.published.last?.setup == nil })
        #expect(fixture.published.last?.sourceNeeded == nil && fixture.published.last?.failure == nil)
        #expect(fixture.lines("args").last == "vm image create --xcode 27D5 --source ghcr.io/c/x:27.1 --json --api 1")
        await fixture.end()
    }

    @Test func aCancelledRetryLeavesNoSourceRequest() async throws {
        let fixture = try Fixture()
        try fixture.write("no-source", Self.noSource)
        _ = try await fixture.setup.setUp(VMImageSetupParams(xcode: "27D5"))
        #expect(await waitFor { fixture.published.last?.sourceNeeded != nil && fixture.published.last?.setup == nil })
        _ = try await fixture.setup.setUp(VMImageSetupParams(xcode: "27D5", source: "ghcr.io/c/x:27"))
        #expect(await waitFor { fixture.lines("creates").count == 2 })
        _ = await fixture.setup.cancel()
        #expect(await waitFor { fixture.published.last?.setup == nil })
        #expect(fixture.published.last?.sourceNeeded == nil && fixture.published.last?.failure == nil)
        await fixture.end()
    }

    @Test func aJSONLineOfAnotherKindIsNoSourceRequest() async throws {
        let fixture = try Fixture()
        try fixture.write("no-source", #"{"api":1,"kind":"other","xcodeBuild":"27D5","repository":"r"}"#)
        _ = try await fixture.setup.setUp(VMImageSetupParams(xcode: "27D5"))
        #expect(await waitFor { fixture.published.last?.setup == nil })
        #expect(fixture.published.last?.sourceNeeded == nil)
        #expect(fixture.published.last?.failure?.hasPrefix("no registry image") == true)
        await fixture.end()
    }

    @Test(arguments: [
        VMImageSetupParams(xcode: ""), VMImageSetupParams(xcode: "-x"), VMImageSetupParams(xcode: "../Xcode"),
        VMImageSetupParams(xcode: "27 2"), VMImageSetupParams(xcode: String(repeating: "2", count: 65)),
        VMImageSetupParams(source: ""), VMImageSetupParams(source: "--all"), VMImageSetupParams(source: "a b"),
        VMImageSetupParams(source: "r:\n27"), VMImageSetupParams(source: String(repeating: "r", count: 257)),
    ])
    func setUpRefusesWhatIsNoXcodeOrSource(params: VMImageSetupParams) async throws {
        let fixture = try Fixture()
        await #expect(throws: ProtocolError.self) { try await fixture.setup.setUp(params) }
        #expect(await fixture.setup.status().setup == nil)
        #expect(fixture.lines("creates").isEmpty)
        await fixture.end()
    }
}
