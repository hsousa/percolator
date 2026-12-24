import Darwin
import Foundation
@testable import Slots
import Testing

/// Fake `tart` (`XCSLOT_TART`) and `xcodebuild` (first on PATH): scripts at one fixed temp path shared by every run
/// (Gatekeeper scans each new executable; rewritten, via rename, only when the text changes), behaviour from files in
/// `FAKE_VM_DIR`. The fake guest is `<dir>/guest` (what `tar -x` unpacks) and `<dir>/guest-home`; no VM, ever.
enum FakeVM {
    static let directory: URL = {
        let dir = FileManager.default.temporaryDirectory.appending(path: "xcslot-fake-vm-v5")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        install(tart, at: dir.appending(path: "tart").path)
        install(xcodebuild, at: dir.appending(path: "xcodebuild").path)
        install(xcrun, at: dir.appending(path: "fake-xcrun").path)
        return dir
    }()

    private static func install(_ script: String, at path: String) {
        if (try? String(contentsOfFile: path, encoding: .utf8)) == script, FileManager.default.isExecutableFile(atPath: path) { return }
        let temp = "\(path).tmp-\(getpid())"
        try? script.write(toFile: temp, atomically: false, encoding: .utf8)
        chmod(temp, 0o755)
        rename(temp, path)
    }

    static let tart = #"""
        #!/bin/sh
        d=$FAKE_VM_DIR
        case "$1" in exec) ;; *) echo "$*" >> "$d/calls" ;; esac
        case "$1" in
          list)
            [ -e "$d/no-image" ] || echo "local xcslot-golden-27C5001 85 40 stopped"
            for vm in "$d"/vms/*; do [ -f "$vm" ] && echo "local ${vm##*/} 1 1 stopped"; done
            exit 0 ;;
          clone)
            [ -e "$d/clone-fails" ] && { echo "clone exploded" >&2; exit 2; }
            : > "$d/vms/$3" ;;
          run)
            [ -e "$d/run-dies" ] && { echo "no hypervisor" >&2; exit 1; }
            echo $$ > "$d/pids/$2"
            exec sleep 120 ;;
          stop)
            [ -f "$d/pids/$2" ] || exit 1
            kill "$(cat "$d/pids/$2")" 2> /dev/null
            rm -f "$d/pids/$2" ;;
          delete)
            [ -f "$d/vms/$2" ] || exit 1
            [ -e "$d/slow-delete" ] && sleep 1
            rm "$d/vms/$2" ;;
          rename) [ -e "$d/rename-fails" ] && exit 1; mv "$d/vms/$2" "$d/vms/$3" ;;
          set) [ -f "$d/vms/$2" ] || exit 1 ;;
          exec)
            shift
            if [ "$1" = -i ]; then
              shift
              # tart 2.43.0 drops an exec whose stdin passes ~23 MB (#1473): this one past `stdin-cap` bytes.
              buffer="$d/stdin.$$"
              head -c "$(( $(cat "$d/stdin-cap" 2> /dev/null || echo 4096) + 1 ))" > "$buffer"
              if [ "$(wc -c < "$buffer")" -gt "$(cat "$d/stdin-cap" 2> /dev/null || echo 4096)" ]; then
                rm -f "$buffer"
                echo "Error: unavailable (14): Transport became inactive" >&2
                exit 1
              fi
              exec < "$buffer"
              rm -f "$buffer"
            fi
            clone=$1
            shift
            case "$1" in
              true) echo "exec $clone true" >> "$d/polls"; [ -e "$d/never-boots" ] && exit 1; [ -f "$d/pids/$clone" ]; exit ;;
              xcodebuild) cat "$d/guest-version" 2> /dev/null || printf 'Xcode 27.2\nBuild version 27C5001\n' ;;
              sudo)
                [ -e "$d/copy-fails" ] && { echo "sudo exploded" >&2; exit 1; }
                for last; do :; done
                echo "$last" >> "$d/guest-dirs" ;;
              sh)
                home="$d/guest-home/$clone"
                case "$4" in
                  xcslot-upload)
                    n=$(( $(cat "$d/upload-count" 2> /dev/null || echo 0) + 1 ))
                    echo "$n" > "$d/upload-count"
                    [ "$(cat "$d/upload-fails-at" 2> /dev/null)" = "$n" ] && { echo "upload exploded" >&2; exit 1; }
                    echo "$5 $6" >> "$d/uploads"
                    mkdir -p "$home"
                    if [ "$6" = 0 ]; then cat > "$home/$5"; else cat >> "$home/$5"; fi
                    exit ;;
                  xcslot-extract)
                    [ "$(stat -f %z "$home/$5")" = "$6" ] || { echo "size mismatch" >&2; exit 1; }
                    mkdir -p "$d/guest$8" || exit 1
                    case "$7" in
                      tar) /usr/bin/tar -xf "$home/$5" -C "$d/guest$8" || exit 1 ;;
                      aa) /usr/bin/aa extract -i "$home/$5" -d "$d/guest$8" || exit 1 ;;
                      *) exit 9 ;;
                    esac
                    rm -f "$home/$5"
                    for run in "$d/guest$8"/*.xctestrun; do [ -f "$run" ] && cat "$run" >> "$d/shipped"; done
                    exit 0 ;;
                esac
                case "$3" in
                  *xcslot-vm-env*) cat > "$d/guest-env" ;;
                  *results.xcresult*)
                    [ -e "$d/collect-fails" ] && exit 1
                    exec /usr/bin/tar -C "$d/guest-home/$clone" -cf - results.xcresult ;;
                  *) exit 9 ;;
                esac ;;
              bash)
                shift 4
                echo "$*" >> "$d/test-args"
                mkdir -p "$d/guest-home/$clone/results.xcresult"
                echo "$clone" > "$d/guest-home/$clone/results.xcresult/Info"
                : > "$d/testing-$clone"
                if [ -e "$d/test-blocks" ]; then while [ ! -e "$d/go" ]; do sleep 0.05; done; fi
                cat "$d/test-output" 2> /dev/null || echo "Executed 1 test, with 0 failures"
                exit "$(cat "$d/test-status" 2> /dev/null || echo 0)" ;;
              *) exit 9 ;;
            esac ;;
          *) exit 9 ;;
        esac

        """#

    static let xcodebuild = #"""
        #!/bin/sh
        d=$FAKE_VM_DIR
        if [ "$1" = -version ]; then printf 'Xcode 27.2\nBuild version 27C5001\n'; exit 0; fi
        action=
        for word; do case "$word" in test|test-without-building) action=$word ;; build-for-testing) action=build; break ;; esac; done
        if [ "$action" = test-without-building ]; then
          echo "$*" >> "$d/host-tests"
          while [ $# -gt 0 ]; do [ "$1" = -resultBundlePath ] && bundle=$2; shift; done
          [ -n "$bundle" ] && [ ! -e "$d/no-host-bundle" ] && mkdir -p "$bundle" && echo host > "$bundle/Info"
          : > "$d/host-testing"
          if [ -e "$d/host-blocks" ]; then while [ ! -e "$d/go" ]; do sleep 0.05; done; fi
          echo "HOST OUTPUT"
          exit "$(cat "$d/host-status" 2> /dev/null || echo 0)"
        fi
        echo "$*" >> "$d/builds"
        derived=
        while [ $# -gt 0 ]; do [ "$1" = -derivedDataPath ] && derived=$2; shift; done
        [ -e "$d/build-status" ] && exit "$(cat "$d/build-status")"
        [ -e "$d/no-products" ] && exit 0
        [ -n "$derived" ] || exit 0
        mkdir -p "$derived/Build/Products/Debug/App.app/Contents" "$derived/Build/Products/Debug/App.swiftmodule" || exit 1
        echo app > "$derived/Build/Products/Debug/App.app/Contents/App"
        echo object > "$derived/Build/Products/Debug/App.o"
        echo module > "$derived/Build/Products/Debug/App.swiftmodule/arm64.swiftinterface"
        run=$derived/Build/Products/App_macosx.xctestrun
        if [ -e "$d/testrun" ]; then cp "$d/testrun" "$run"; else echo "${FAKE_BUILD_TAG:-run}" > "$run"; fi

        """#

    /// `XCSLOT_XCRUN` and a shimmed `xcrun`: `xcodebuild …` and `xcresulttool merge a b --output-path out`.
    static let xcrun = #"""
        #!/bin/sh
        d=$FAKE_VM_DIR
        [ "$1" = xcodebuild ] && { shift; exec xcodebuild "$@"; }
        [ "$1 $2" = "xcresulttool merge" ] || exit 9
        [ -e "$d/merge-fails" ] && exit 1
        mkdir -p "$6" && cat "$3/Info" "$4/Info" > "$6/Info"

        """#
}

@Suite(.serialized, .timeLimit(.minutes(1))) struct VMTestCLITests {
    struct Fixture {
        let box: CLISandbox
        let vm: URL
        let project: URL

        init() throws {
            box = try CLISandbox(budget: 1)
            vm = try box.makeDir("vm")
            for sub in ["vm/vms", "vm/pids"] { _ = try box.makeDir(sub) }
            project = try box.makeDir("project")
            try write("let a = 1", to: "Sources/a.swift")
            try write("junk", to: ".build/junk")
        }

        func write(_ text: String, to path: String) throws {
            let url = project.appending(path: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }

        func set(_ name: String, _ text: String = "") throws { try Data(text.utf8).write(to: vm.appending(path: name)) }

        func environment(_ extra: [String: String]) -> [String: String] {
            let fakes = FakeVM.directory.path
            return [
                "XCSLOT_TART": "\(fakes)/tart", "FAKE_VM_DIR": vm.path, "PATH": "\(fakes):/usr/bin:/bin", "HOME": box.dir.path,
                "XCSLOT_VM_POLL": "0.05", "XCSLOT_VM_CHUNK": "4096",
            ].merging(extra) { $1 }
        }

        func launch(_ arguments: [String] = ["test", "-scheme", "App"], env: [String: String] = [:]) throws -> CLIJob {
            try box.launch(["vm", "test"] + arguments, cwd: project, env: environment(env))
        }

        func run(_ arguments: [String] = ["test", "-scheme", "App"], env: [String: String] = [:]) async throws -> (status: Int32?, job: CLIJob) {
            let job = try launch(arguments, env: env)
            return (await job.wait(), job)
        }

        func text(_ name: String) -> String { (try? String(contentsOf: vm.appending(path: name), encoding: .utf8)) ?? "" }
        func lines(_ name: String) -> [String] { text(name).split(separator: "\n").map(String.init) }
        func list(_ url: URL) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []).sorted() }
        var clones: [String] { list(vm.appending(path: "vms")) }
        var running: [String] { list(vm.appending(path: "pids")) }
        var results: URL { project.appending(path: ".build/xcslot-vm/results") }
        func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }
    }

    @Test func theImageIsLockedWhileItsCloneExists() async throws {
        let fixture = try Fixture()
        try fixture.set("test-blocks")
        let root = fixture.box.vmImages
        let job = try fixture.launch()
        #expect(await waitFor { !fixture.lines("test-args").isEmpty })
        #expect(try VMImageLock.acquire(folder: root, image: "xcslot-golden-27C5001", shared: false) == nil)
        try fixture.set("go")
        #expect(await job.wait() == 0, "\(job.stderr)")
        #expect(await waitFor { (try? VMImageLock.acquire(folder: root, image: "xcslot-golden-27C5001", shared: false)) != nil })
    }

    @Test func aStoreThatCannotLockStillRuns() async throws {
        let fixture = try Fixture()
        try Data().write(to: fixture.box.vmImages)
        let result = try await fixture.run()
        #expect(result.status == 0, "\(result.job.stderr)")
        #expect(result.job.stderr.contains("cannot lock xcslot-golden-27C5001"), "\(result.job.stderr)")
    }

    @Test func anImageBeingRebuiltIsNotCloned() async throws {
        let fixture = try Fixture()
        let held = try #require(try VMImageLock.acquire(folder: fixture.box.vmImages, image: "xcslot-golden-27C5001", shared: false))
        let result = try await fixture.run()
        #expect(result.status == 1)
        #expect(result.job.stderr.contains("being rebuilt or deleted"), "\(result.job.stderr)")
        #expect(!fixture.lines("calls").contains { $0.hasPrefix("clone") })
        held.release()
    }

    @Test func aPassingRunCopiesInRunsCollectsAndCleansUp() async throws {
        let fixture = try Fixture()
        let bundle = fixture.box.dir.appending(path: "out/mine.xcresult")
        let result = try await fixture.run(
            ["test", "-scheme", "App", "-only-testing:AppUITests/A", "-resultBundlePath", bundle.path], env: ["TEST_RUNNER_TOKEN": "s3cret"]
        )
        #expect(result.status == 0, "\(result.job.stderr)")
        #expect(result.job.stdout.contains("Executed 1 test"))
        let build = try #require(fixture.lines("builds").first)
        let derived = fixture.project.appending(path: ".build/xcslot-vm/DerivedData").path
        #expect(build.hasPrefix("-scheme App build-for-testing CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= -derivedDataPath \(derived)"))
        #expect(!build.contains("only-testing"))
        let guest = fixture.vm.appending(path: "guest\(fixture.project.path)")
        #expect(fixture.exists(guest.appending(path: "Sources/a.swift")))
        #expect(!fixture.exists(guest.appending(path: ".build/junk")))
        #expect(fixture.exists(fixture.vm.appending(path: "guest\(derived)/Build/Products/App_macosx.xctestrun")))
        #expect(fixture.text("test-args") == "\(fixture.project.path) \(derived)/Build/Products/App_macosx.xctestrun test-without-building "
            + "-xctestrun \(derived)/Build/Products/App_macosx.xctestrun -destination platform=macOS -only-testing:AppUITests/A\n")
        #expect(fixture.text("guest-env") == "export TEST_RUNNER_TOKEN='s3cret'\nexport XCSLOT_DISABLE='1'\n")
        #expect(fixture.clones.isEmpty && fixture.running.isEmpty)
        let calls = fixture.lines("calls")
        #expect(calls.contains { $0.hasPrefix("clone xcslot-golden-27C5001 xcslot-run-vm") })
        #expect(calls.contains { $0.hasPrefix("run xcslot-run-vm") && $0.contains("--no-graphics") })
        #expect(!calls.contains { $0.hasPrefix("set ") }, "no XCSLOT_VM_DISPLAY: the image's display")
        let folder = try #require(fixture.list(fixture.results).first)
        let out = fixture.results.appending(path: folder)
        #expect(fixture.list(out) == ["results.xcresult", "ui.log"])
        #expect(try String(contentsOf: out.appending(path: "ui.log"), encoding: .utf8).contains("Executed 1 test"))
        #expect(fixture.exists(bundle.appending(path: "Info")))
        #expect(result.job.stderr.contains("xcslot: vm results in \(out.path)"))
        for pool in ["vm", "xcode", "tests", "vm-tests"] { #expect(fixture.box.tickets(pool).isEmpty) }
        let history = try String(contentsOf: fixture.box.home.appending(path: "v1/history/runs.jsonl"), encoding: .utf8)
        #expect(!history.contains("s3cret"))
        for label in ["xcodebuild build-for-testing App", "boot xcodebuild test App", "test xcodebuild test App", "vm xcodebuild test App"] {
            #expect(history.contains(label), "no run labelled \(label)")
        }
    }

    /// #1562: only the `vm` limit applies: a booted VM never waits for a simulator run's `tests` slot, or takes one.
    @Test func theTestStepTakesNoTestsSlot() async throws {
        let fixture = try Fixture()
        try fixture.box.store.setBudget(pool: "tests", budget: 1)
        let holder = try fixture.box.launch(["run", "--pool", "tests", "--"] + fixture.box.blocker("simulator"))
        #expect(await eventually { fixture.box.orderLines().contains("simulator-start") })
        let result = try await fixture.run(env: ["XCSLOT_MAX_WAIT": "2"])
        #expect(result.status == 0, "\(result.job.stderr)")
        #expect(holder.isRunning)
        fixture.box.go("simulator")
        #expect(await holder.wait() == 0)
        let history = try String(contentsOf: fixture.box.home.appending(path: "v1/history/runs.jsonl"), encoding: .utf8)
        let step = history.split(separator: "\n").filter { $0.contains("test xcodebuild test App vm") }
        #expect(step.count == 1 && step.allSatisfy { $0.contains(#""pool":"vm-tests""#) }, "\(step)")
    }

    /// Each `tart exec -i` carries at most one chunk (the fake drops a stdin past 4096 bytes, as tart 2.43.0 does past
    /// ~23 MB): an archive bigger than that goes up in pieces appended to one guest file, extracted once (#1473).
    @Test func payloadsGoUpInChunksUnderTheStdinLimit() async throws {
        let fixture = try Fixture()
        try fixture.write(String(repeating: "x", count: 20_000), to: "Sources/big.txt")
        let result = try await fixture.run()
        #expect(result.status == 0, "\(result.job.stderr)")
        let uploads = fixture.lines("uploads")
        let checkout = uploads.filter { $0.hasPrefix(".xcslot-vm-checkout.tar ") }
        #expect(checkout.count >= 6, "\(uploads)")
        #expect(checkout.first == ".xcslot-vm-checkout.tar 0")
        #expect(checkout.dropFirst().allSatisfy { $0 == ".xcslot-vm-checkout.tar 1" })
        #expect(uploads.contains(".xcslot-vm-products.aar 0"))
        let guest = fixture.vm.appending(path: "guest\(fixture.project.path)")
        #expect(try String(contentsOf: guest.appending(path: "Sources/big.txt"), encoding: .utf8).count == 20_000)
        let home = try #require(fixture.list(fixture.vm.appending(path: "guest-home")).first)
        #expect(!fixture.list(fixture.vm.appending(path: "guest-home/\(home)")).contains { $0.hasPrefix(".xcslot-vm-") && $0 != ".xcslot-vm-env" })
    }

    /// The products ship compressed and without build intermediates (`*.o`, `*.swiftmodule`) no test loads.
    @Test func productsShipWithoutBuildIntermediates() async throws {
        let fixture = try Fixture()
        let result = try await fixture.run()
        #expect(result.status == 0, "\(result.job.stderr)")
        let products = fixture.vm.appending(path: "guest\(fixture.project.path)/.build/xcslot-vm/DerivedData/Build/Products")
        #expect(fixture.exists(products.appending(path: "App_macosx.xctestrun")))
        #expect(fixture.exists(products.appending(path: "Debug/App.app/Contents/App")))
        #expect(!fixture.exists(products.appending(path: "Debug/App.o")))
        #expect(!fixture.exists(products.appending(path: "Debug/App.swiftmodule")))
    }

    @Test(arguments: ["1", "3"])
    func aChunkThatFailsMidCopyFailsTheCopyStep(failing: String) async throws {
        let fixture = try Fixture()
        try fixture.write(String(repeating: "x", count: 20_000), to: "Sources/big.txt")
        try fixture.set("upload-fails-at", failing)
        let result = try await fixture.run()
        #expect(result.status == 1, "\(result.job.stderr)")
        #expect(result.job.stderr.contains("xcslot: vm copy failed: "), "\(result.job.stderr)")
        #expect(fixture.lines("test-args").isEmpty)
        #expect(fixture.clones.isEmpty && fixture.running.isEmpty)
        #expect(fixture.box.tickets("vm").isEmpty)
    }

    @Test func theDisplayKnobSetsTheCloneBeforeItBoots() async throws {
        let fixture = try Fixture()
        let result = try await fixture.run(env: ["XCSLOT_VM_DISPLAY": "1440x900pt"])
        #expect(result.status == 0, "\(result.job.stderr)")
        let calls = fixture.lines("calls")
        let set = try #require(calls.firstIndex { $0.hasPrefix("set xcslot-run-vm") && $0.hasSuffix(" --display 1440x900pt") })
        let clone = try #require(calls.firstIndex { $0.hasPrefix("clone ") })
        let run = try #require(calls.firstIndex { $0.hasPrefix("run ") })
        #expect(clone < set && set < run)
    }

    @Test func anInvalidDisplayIsANoteAndTheImagesOwn() async throws {
        let fixture = try Fixture()
        let result = try await fixture.run(env: ["XCSLOT_VM_DISPLAY": "huge"])
        #expect(result.status == 0, "\(result.job.stderr)")
        #expect(!fixture.lines("calls").contains { $0.hasPrefix("set ") })
        #expect(result.job.stderr.contains("xcslot: ignoring XCSLOT_VM_DISPLAY=huge (want <W>x<H>[pt|px])"))
    }

    @Test func aGitCheckoutShipsItsRootWithoutIgnoredFiles() async throws {
        let fixture = try Fixture()
        let initialized = try await fixture.box.run(["-c", "/usr/bin/git init -q ."], cwd: fixture.project, launcher: ["/bin/sh"], useBinary: false)
        #expect(initialized.status == 0)
        try fixture.write("secret.txt\n", to: ".gitignore")
        try fixture.write("x", to: "secret.txt")
        try fixture.write("y", to: "app/b.swift")
        let job = try fixture.box.launch(
            ["vm", "test", "test", "-scheme", "App"], cwd: fixture.project.appending(path: "app"), env: fixture.environment([:])
        )
        #expect(await job.wait() == 0, "\(job.stderr)")
        let guest = fixture.vm.appending(path: "guest\(fixture.project.path)")
        #expect(fixture.exists(guest.appending(path: "app/b.swift")))
        #expect(fixture.exists(guest.appending(path: "Sources/a.swift")))
        #expect(!fixture.exists(guest.appending(path: "secret.txt")))
        #expect(!fixture.exists(guest.appending(path: ".git")))
    }

    @Test func aPrebuiltTestRunSkipsTheHostBuild() async throws {
        let fixture = try Fixture()
        try fixture.write("run", to: "Products/P.xctestrun")
        let result = try await fixture.run(["test-without-building", "-xctestrun", "Products/P.xctestrun"])
        #expect(result.status == 0, "\(result.job.stderr)")
        #expect(fixture.lines("builds").isEmpty)
        #expect(fixture.text("test-args").contains("-xctestrun \(fixture.project.path)/Products/P.xctestrun "))
        #expect(fixture.exists(fixture.vm.appending(path: "guest\(fixture.project.path)/Products/P.xctestrun")))
    }

    @Test(arguments: [
        ("test-status", "65", Int32(65)), ("test-output", "Executed 0 tests, with 0 failures", 1),
        ("test-output", "Executed 2 tests\nRestarting after unexpected exit, crash or test timeout", 1),
    ])
    func theTestsExitStatusAndCleanup(file: String, content: String, status: Int32) async throws {
        let fixture = try Fixture()
        try fixture.set(file, content)
        let result = try await fixture.run()
        #expect(result.status == status, "\(result.job.stderr)")
        #expect(fixture.clones.isEmpty && fixture.running.isEmpty)
        #expect(fixture.box.tickets("vm").isEmpty)
        #expect(fixture.list(fixture.results).count == 1)
    }

    @Test(arguments: [
        ("clone-fails", "clone"), ("never-boots", "boot"), ("run-dies", "boot"), ("guest-version", "xcode"), ("copy-fails", "copy"),
        ("collect-fails", "collect"),
    ])
    func aVMFailureExitsOneAndDeletesTheClone(file: String, step: String) async throws {
        let fixture = try Fixture()
        try fixture.set(file, "Xcode 27.1\nBuild version 27B1\n")
        let env = file == "never-boots" ? ["XCSLOT_VM_BOOT_TIMEOUT": "1"] : [:]
        let result = try await fixture.run(env: env)
        #expect(result.status == 1, "\(result.job.stderr)")
        #expect(result.job.stderr.contains("xcslot: vm \(step) failed: "), "\(result.job.stderr)")
        #expect(fixture.clones.isEmpty && fixture.running.isEmpty)
        #expect(fixture.box.tickets("vm").isEmpty)
    }

    @Test func aFailedHostBuildKeepsItsStatusAndTakesNoSeat() async throws {
        let fixture = try Fixture()
        try fixture.set("build-status", "65")
        let result = try await fixture.run()
        #expect(result.status == 65)
        #expect(!fixture.lines("calls").contains { $0.hasPrefix("clone") })
    }

    @Test(arguments: [(["XCSLOT_TART": "/nonexistent/tart"], false), ([:], true)])
    func noTartOrImageIsUnavailable(env: [String: String], noImage: Bool) async throws {
        let fixture = try Fixture()
        if noImage { try fixture.set("no-image") }
        let result = try await fixture.run(env: env)
        #expect(result.status == 1)
        #expect(result.job.stderr.contains("xcslot: vm unavailable: "), "\(result.job.stderr)")
        #expect(fixture.lines("builds").isEmpty)
    }

    @Test func anExistingResultBundleFailsBeforeTheBuild() async throws {
        let fixture = try Fixture()
        try fixture.write("old", to: "old.xcresult/Info")
        let result = try await fixture.run(["test", "-scheme", "App", "-resultBundlePath", "old.xcresult"])
        #expect(result.status == 1)
        #expect(result.job.stderr.contains("already exists"))
        #expect(fixture.lines("builds").isEmpty)
    }

    @Test func sigtermDuringTheTestsDeletesTheCloneAndReleasesTheSeat() async throws {
        let fixture = try Fixture()
        try fixture.set("test-blocks")
        let job = try fixture.launch()
        #expect(await eventually { fixture.list(fixture.vm).contains { $0.hasPrefix("testing-") } })
        job.signal(SIGTERM)
        #expect(await job.wait() == 128 + SIGTERM, "\(job.stderr)")
        #expect(fixture.clones.isEmpty && fixture.running.isEmpty)
        for pool in ["vm", "tests", "vm-tests"] { #expect(fixture.box.tickets(pool).isEmpty) }
        let folder = try #require(fixture.list(fixture.results).first)
        #expect(!fixture.list(fixture.results.appending(path: folder)).contains(".running"))
    }

    @Test func aThirdRunWaitsForASeatAndTheSweepSparesLiveClones() async throws {
        let fixture = try Fixture()
        try fixture.set("test-blocks")
        try Data().write(to: fixture.vm.appending(path: "vms/xcslot-run-vm999-pid99999999"))
        // Seat-only names are the old shared store's (ADR 0030): a store of its own can't tell whose seat it is.
        try Data().write(to: fixture.vm.appending(path: "vms/xcslot-run-vm998"))
        let jobs = try (0..<3).map { _ in try fixture.launch() }
        func testing() -> Int { fixture.list(fixture.vm).filter { $0.hasPrefix("testing-") }.count }
        #expect(await eventually { testing() == 2 && jobs.contains { $0.stderr.contains("xcslot: waiting") && $0.stderr.contains("vm") } })
        #expect(fixture.clones.count == 3, "the dead one is gone, both live clones and the legacy one stay: \(fixture.clones)")
        #expect(!fixture.clones.contains("xcslot-run-vm999-pid99999999") && fixture.clones.contains("xcslot-run-vm998"))
        #expect(fixture.clones.filter { $0 != "xcslot-run-vm998" }.allSatisfy { $0.wholeMatch(of: /xcslot-run-vm[0-9]+-pid[0-9]+/) != nil })
        #expect(!fixture.lines("calls").contains { $0.hasPrefix("delete xcslot-run-vm") && !$0.hasSuffix("pid99999999") && !$0.isEmpty && fixture.clones.contains(String($0.dropFirst(7))) })
        try fixture.set("go")
        for job in jobs { #expect(await job.wait() == 0, "\(job.stderr)") }
        #expect(fixture.clones == ["xcslot-run-vm998"])
        #expect(fixture.list(fixture.results).count == 3)
    }

    @Test func aKeptCloneIsStoppedAndRenamedOutOfTheSweep() async throws {
        let fixture = try Fixture()
        let first = try await fixture.run(env: ["XCSLOT_VM_KEEP": "1"])
        #expect(first.status == 0, "\(first.job.stderr)")
        let kept = fixture.clones
        #expect(kept.count == 1 && kept[0].hasPrefix("xcslot-keep-vm"))
        #expect(fixture.running.isEmpty)
        #expect(first.job.stderr.contains(kept.first ?? "?"))
        let second = try await fixture.run()
        #expect(second.status == 0)
        #expect(fixture.clones == kept)
    }

    @Test func resultsKeepTheNewestFiveAndEveryLiveRun() async throws {
        let fixture = try Fixture()
        for day in 1...6 { try fixture.write("log", to: ".build/xcslot-vm/results/2020010\(day)-000000-vm\(day)/ui.log") }
        try fixture.write("\(getpid())", to: ".build/xcslot-vm/results/20190101-000000-vm0/.running")
        try fixture.write("keep", to: ".build/xcslot-vm/results/notes/x")
        let result = try await fixture.run()
        #expect(result.status == 0, "\(result.job.stderr)")
        let left = fixture.list(fixture.results)
        #expect(left.count == 7, "\(left)")
        #expect(left.contains("20190101-000000-vm0") && left.contains("notes"))
        #expect(!left.contains("20200101-000000-vm1") && !left.contains("20200102-000000-vm2"))
        #expect(left.contains("20200103-000000-vm3"))
    }

    @Test func aSecondSignalNeverStopsTheCleanup() async throws {
        let fixture = try Fixture()
        try fixture.set("test-blocks")
        try fixture.set("slow-delete")
        let job = try fixture.launch()
        #expect(await eventually { fixture.list(fixture.vm).contains { $0.hasPrefix("testing-") } })
        job.signal(SIGINT)
        #expect(await eventually { fixture.lines("calls").contains { $0.hasPrefix("delete ") } })
        job.signal(SIGINT)
        #expect(await job.wait() == 128 + SIGINT, "\(job.stderr)")
        #expect(fixture.clones.isEmpty && fixture.running.isEmpty)
    }

    @Test func sigtermWhileBootingDeletesTheCloneAndStopsTheVM() async throws {
        let fixture = try Fixture()
        try fixture.set("never-boots")
        let job = try fixture.launch()
        #expect(await eventually { !fixture.text("polls").isEmpty })
        job.signal(SIGTERM)
        #expect(await job.wait() == 128 + SIGTERM, "\(job.stderr)")
        #expect(fixture.clones.isEmpty && fixture.running.isEmpty)
        for pool in ["vm", "xcode"] { #expect(fixture.box.tickets(pool).isEmpty) }
        #expect(!job.stderr.contains("failed: "))
    }

    @Test func aTestRunPastItsCapExits124AndCleansUp() async throws {
        let fixture = try Fixture()
        try fixture.set("test-blocks")
        let result = try await fixture.run(env: ["XCSLOT_MAX_RUN": "3s", "XCSLOT_SAMPLE": "/usr/bin/true"])
        // The fake guest loop outlives a killed `tart exec` only until `go`.
        try fixture.set("go")
        #expect(result.status == 124, "\(result.job.stderr)")
        #expect(fixture.clones.isEmpty && fixture.running.isEmpty)
        #expect(fixture.box.tickets("vm").isEmpty)
    }

    @Test func withoutAQueueTheCloneIsNamedByPid() async throws {
        let fixture = try Fixture()
        try Data().write(to: fixture.vm.appending(path: "vms/xcslot-run-pid\(getpid())"))
        try Data().write(to: fixture.vm.appending(path: "vms/xcslot-run-pid99999999"))
        let result = try await fixture.run(env: ["XCSLOT_DISABLE": "1"])
        #expect(result.status == 0, "\(result.job.stderr)")
        #expect(fixture.lines("calls").contains { $0.hasPrefix("clone xcslot-golden-27C5001 xcslot-run-pid") })
        #expect(fixture.clones == ["xcslot-run-pid\(getpid())"], "a live pid's clone stays, a dead one goes")
    }

    @Test func theCallersDerivedDataHoldsTheProducts() async throws {
        let fixture = try Fixture()
        let result = try await fixture.run(["test", "-scheme", "App", "-derivedDataPath", "mine"])
        #expect(result.status == 0, "\(result.job.stderr)")
        #expect(fixture.exists(fixture.vm.appending(path: "guest\(fixture.project.path)/mine/Build/Products/App_macosx.xctestrun")))
    }

    @Test func withoutGitTheProjectsFolderIsCopied() async throws {
        let fixture = try Fixture()
        try fixture.write("p", to: "nested/App.xcodeproj/project.pbxproj")
        try fixture.write("-n", to: "nested/-n")
        let result = try await fixture.run(["test", "-project", "nested/App.xcodeproj", "-scheme", "App"])
        #expect(result.status == 0, "\(result.job.stderr)")
        let guest = fixture.vm.appending(path: "guest\(fixture.project.path)")
        #expect(fixture.exists(guest.appending(path: "nested/-n")))
        #expect(!fixture.exists(guest.appending(path: "Sources")))
    }

    @Test func theHomeFolderIsNeverCopied() async throws {
        let fixture = try Fixture()
        let result = try await fixture.run(env: ["HOME": fixture.project.path])
        #expect(result.status == 1)
        #expect(result.job.stderr.contains("xcslot: vm copy failed: "), "\(result.job.stderr)")
        #expect(fixture.lines("builds").isEmpty)
    }

    @Test(arguments: [["vm"], ["vm", "test"], ["vm", "image"], ["vm", "stage"], ["vm", "boot"], ["vm", "build"]])
    func badCommandLinesAreUsageErrors(arguments: [String]) async throws {
        let fixture = try Fixture()
        #expect(try await fixture.box.run(arguments, env: fixture.environment([:])).status == 64)
    }

    @Test func aBuildThatLeavesNoTestRunFails() async throws {
        let fixture = try Fixture()
        try fixture.set("no-products")
        let result = try await fixture.run()
        #expect(result.status == 1)
        #expect(result.job.stderr.contains("xcslot: vm build failed: no .xctestrun in "), "\(result.job.stderr)")
        #expect(!fixture.lines("calls").contains { $0.hasPrefix("clone") })
    }

    @Test(arguments: [("missing.xctestrun", "vm build failed: no file at"), ("../Loose.xctestrun", "vm copy failed: ")])
    func aPrebuiltTestRunThatCannotBeShippedFails(path: String, message: String) async throws {
        let fixture = try Fixture()
        try Data().write(to: fixture.box.dir.appending(path: "Loose.xctestrun"))
        let result = try await fixture.run(["test-without-building", "-xctestrun", path])
        #expect(result.status == 1)
        #expect(result.job.stderr.contains(message), "\(result.job.stderr)")
        #expect(!fixture.lines("calls").contains { $0.hasPrefix("clone") })
    }

    @Test func tartIsFoundOnPath() async throws {
        let fixture = try Fixture()
        try fixture.set("no-image")
        let result = try await fixture.run(env: ["XCSLOT_TART": ""])
        #expect(result.job.stderr.contains("no image xcslot-golden-27C5001"), "\(result.job.stderr)")
    }

    @Test func aCloneThatCannotBeRenamedIsStillReported() async throws {
        let fixture = try Fixture()
        try fixture.set("rename-fails")
        let result = try await fixture.run(env: ["XCSLOT_VM_KEEP": "1", "XCSLOT_VM_RESULTS_KEEP": "nope"])
        #expect(result.status == 0, "\(result.job.stderr)")
        #expect(fixture.clones.count == 1 && fixture.clones[0].hasPrefix("xcslot-run-vm"))
        #expect(result.job.stderr.contains("the next run's sweep may delete it"))
        #expect(result.job.stderr.contains("xcslot: ignoring invalid XCSLOT_VM_RESULTS_KEEP=nope"))
    }

    /// Two runs of one checkout share its DerivedData: each ships what its own build left, not a later one's.
    @Test func aRunShipsItsOwnBuildsProducts() async throws {
        let fixture = try Fixture()
        try fixture.set("test-blocks")
        let seat = ["XCSLOT_VM_BUDGET": "1"]
        let holder = try fixture.launch(env: seat)
        #expect(await eventually { fixture.list(fixture.vm).contains { $0.hasPrefix("testing-") } })
        let first = try fixture.launch(env: seat.merging(["FAKE_BUILD_TAG": "first"]) { $1 })
        #expect(await eventually { first.stderr.contains("xcslot: waiting") })
        let second = try fixture.launch(env: seat.merging(["FAKE_BUILD_TAG": "second"]) { $1 })
        #expect(await eventually { second.stderr.contains("xcslot: waiting") })
        try fixture.set("go")
        for job in [holder, first, second] { #expect(await job.wait() == 0, "\(job.stderr)") }
        #expect(fixture.lines("shipped") == ["run", "first", "second"])
        #expect(fixture.list(fixture.project.appending(path: ".build/xcslot-vm/products")).isEmpty)
    }

    @Test func aFailedBuildLeavesNoSnapshotAndADeadRunsIsRemoved() async throws {
        let fixture = try Fixture()
        try fixture.write("x", to: ".build/xcslot-vm/products/99999999/old")
        try fixture.set("build-status", "65")
        #expect(try await fixture.run().status == 65)
        #expect(fixture.list(fixture.project.appending(path: ".build/xcslot-vm/products")).isEmpty)
    }

    /// A caller already holding a vm seat shares its seq with its siblings: no clone is named after it.
    @Test func aRunInsideAVMTicketNamesItsCloneByPid() async throws {
        let fixture = try Fixture()
        let result = try await fixture.run(env: ["XCSLOT_HELD": "vm", "XCSLOT_TICKET": "vm:7"])
        #expect(result.status == 0, "\(result.job.stderr)")
        #expect(fixture.lines("calls").contains { $0.hasPrefix("clone xcslot-golden-27C5001 xcslot-run-pid") })
    }

    @Test func nestedRepositoriesShipWithoutTheirIgnoredFiles() async throws {
        let fixture = try Fixture()
        let initialized = try await fixture.box.run(
            ["-c", "/usr/bin/git init -q . && /usr/bin/git init -q nested"], cwd: fixture.project, launcher: ["/bin/sh"], useBinary: false
        )
        #expect(initialized.status == 0)
        try fixture.write("junk\n", to: "nested/.gitignore")
        try fixture.write("x", to: "nested/junk")
        try fixture.write("y", to: "nested/kept")
        let result = try await fixture.run()
        #expect(result.status == 0, "\(result.job.stderr)")
        let guest = fixture.vm.appending(path: "guest\(fixture.project.path)")
        #expect(fixture.exists(guest.appending(path: "nested/kept")))
        #expect(!fixture.exists(guest.appending(path: "nested/junk")))
    }

    /// A stalled reader of our stdout delays the output, never what the run is judged by.
    @Test func aSlowConsumerGetsTheSameVerdictAndAWholeLog() async throws {
        let fixture = try Fixture()
        try fixture.set("test-output", String(repeating: String(repeating: "x", count: 99) + "\n", count: 1500) + "Executed 1 test\n")
        let job = try fixture.box.launch(
            ["-c", #"{ "$0" "$@"; echo $? > status; } | { sleep 8; cat > consumed; }"#, fixture.box.binary, "vm", "test", "test"],
            cwd: fixture.project, launcher: ["/bin/sh"], useBinary: false, env: fixture.environment([:])
        )
        #expect(await job.wait() == 0)
        #expect(try String(contentsOf: fixture.project.appending(path: "status"), encoding: .utf8) == "0\n", "\(job.stderr)")
        let folder = try #require(fixture.list(fixture.results).first)
        #expect(try String(contentsOf: fixture.results.appending(path: "\(folder)/ui.log"), encoding: .utf8).contains("Executed 1 test"))
    }
}
