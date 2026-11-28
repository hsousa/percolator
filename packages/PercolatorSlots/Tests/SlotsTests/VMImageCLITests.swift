import Darwin
import Foundation
@testable import Slots
import Testing

/// Fake `tart` (`XCSLOT_TART`) and `xcodebuild`, installed as in `VMTestCLITests`: one fixed path, behaviour from files in
/// `FAKE_VM_DIR`. `rows` holds `tart list`'s entries, one `source name size` per line. No VM, no download, ever.
private enum FakeImageTart {
    static let directory: URL = {
        let dir = FileManager.default.temporaryDirectory.appending(path: "xcslot-fake-vm-image-v3")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        install(tart, at: dir.appending(path: "tart").path)
        install(xcodebuild, at: dir.appending(path: "xcodebuild").path)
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
        has() { awk -v n="$1" '$2 == n { found = 1 } END { exit !found }' "$d/rows"; }
        drop() { awk -v n="$1" '$2 != n' "$d/rows" > "$d/rows.new" && mv "$d/rows.new" "$d/rows"; }
        case "$1" in exec|list) ;; *) echo "$*" >> "$d/calls" ;; esac
        case "$1" in
          --version) echo "2.33.0" ;;
          list)
            if [ "$2" = --format ]; then
              awk 'BEGIN { printf "[" } { printf "%s{\"Source\":\"%s\",\"Name\":\"%s\",\"Size\":%s}", (NR > 1 ? "," : ""), $1, $2, $3 } END { print "]" }' "$d/rows"
            else
              cat "$d/rows"
            fi ;;
          pull)
            [ -e "$d/pull-fails" ] && { echo "no network" >&2; exit 1; }
            has "$2" && exit 0
            echo "OCI $2 60" >> "$d/rows"
            echo "OCI ${2%:*}@sha256:new 60" >> "$d/rows" ;;
          clone)
            [ -e "$d/clone-fails" ] && exit 1
            has "$2" || exit 1
            echo "local $3 85" >> "$d/rows" ;;
          delete)
            has "$2" || exit 1
            grep -qxF "$2" "$d/delete-fails" 2> /dev/null && exit 1
            if grep -qxF "$2" "$d/delete-blocks" 2> /dev/null; then
              : > "$d/deleting"
              while [ ! -e "$d/go" ]; do sleep 0.05; done
            fi
            drop "$2" ;;
          set) [ -e "$d/set-fails" ] && { echo "set exploded" >&2; exit 2; }; exit 0 ;;
          run) echo $$ > "$d/pids/$2"; exec sleep 120 ;;
          stop)
            [ -e "$d/stop-fails" ] && exit 1
            [ -f "$d/pids/$2" ] || exit 1
            kill "$(cat "$d/pids/$2")" 2> /dev/null
            rm -f "$d/pids/$2" ;;
          rename)
            [ -e "$d/rename-fails" ] && exit 1
            drop "$2"; echo "local $3 85" >> "$d/rows" ;;
          exec)
            clone=$2
            shift 2
            echo "$clone $*" >> "$d/guest"
            case "$1" in
              true) [ -f "$d/pids/$clone" ]; exit ;;
              xcodebuild) cat "$d/guest-version" 2> /dev/null || printf 'Xcode 27.2\nBuild version 27C5001\n' ;;
              sudo) [ ! -e "$d/no-sudo" ] ;;
              sh)
                : > "$d/installing"
                if [ -e "$d/install-blocks" ]; then while [ ! -e "$d/go" ]; do sleep 0.05; done; fi
                [ ! -e "$d/brew-fails" ] ;;
              *) exit 9 ;;
            esac ;;
          *) exit 9 ;;
        esac

        """#

    static let xcodebuild = #"""
        #!/bin/sh
        if [ "$1" = -version ] && [ -f "$FAKE_VM_DIR/host-version" ]; then cat "$FAKE_VM_DIR/host-version"; exit 0; fi
        if [ "$1" = -version ]; then printf 'Xcode 27.2\nBuild version 27C5001\n'; exit 0; fi
        exit 9

        """#
}

@Suite(.serialized, .timeLimit(.minutes(1))) struct VMImageCLITests {
    static let current = "xcslot-golden-27C5001"
    static let ref = "ghcr.io/cirruslabs/macos-golden-gate-xcode:27.2"

    struct Fixture {
        let box: CLISandbox
        let vm: URL

        init(rows: [String] = []) throws {
            box = try CLISandbox(budget: 1)
            vm = try box.makeDir("vm")
            _ = try box.makeDir("vm/pids")
            try Data(rows.map { "\($0)\n" }.joined().utf8).write(to: vm.appending(path: "rows"))
        }

        func set(_ name: String, _ text: String = "") throws { try Data(text.utf8).write(to: vm.appending(path: name)) }

        func environment(_ extra: [String: String] = [:]) -> [String: String] {
            let fakes = FakeImageTart.directory.path
            return [
                "XCSLOT_TART": "\(fakes)/tart", "FAKE_VM_DIR": vm.path, "PATH": "\(fakes):/usr/bin:/bin", "HOME": box.dir.path,
                "XCSLOT_VM_POLL": "0.05", "XCSLOT_VM_FREE_BYTES": "200000000000",
            ].merging(extra) { $1 }
        }

        func launch(_ arguments: [String], env: [String: String] = [:]) throws -> CLIJob {
            try box.launch(["vm", "image"] + arguments, cwd: box.dir, env: environment(env))
        }

        func run(_ arguments: [String], env: [String: String] = [:]) async throws -> (status: Int32?, job: CLIJob) {
            let job = try launch(arguments, env: env)
            return (await job.wait(), job)
        }

        func lines(_ name: String) -> [String] {
            ((try? String(contentsOf: vm.appending(path: name), encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
        }

        var names: [String] { lines("rows").compactMap { $0.split(separator: " ").dropFirst().first.map(String.init) }.sorted() }
        var running: [String] { (try? FileManager.default.contentsOfDirectory(atPath: vm.appending(path: "pids").path)) ?? [] }
        func exists(_ name: String) -> Bool { FileManager.default.fileExists(atPath: vm.appending(path: name).path) }
    }

    @Test func createBuildsTheImageAndLeavesNothingElse() async throws {
        let fixture = try Fixture()
        let result = try await fixture.run(["create"])
        #expect(result.status == 0, "\(result.job.stderr)")
        #expect(fixture.names == [Self.current])
        #expect(fixture.running.isEmpty)
        let temp = "\(Self.current).tmp"
        let calls = fixture.lines("calls").filter { !$0.hasPrefix("run ") }
        #expect(calls == [
            "pull \(Self.ref)", "clone \(Self.ref) \(temp)", "delete \(Self.ref)",
            "delete ghcr.io/cirruslabs/macos-golden-gate-xcode@sha256:new", "set \(temp) --cpu 4 --memory 8192",
            "stop \(temp) --timeout 60", "rename \(temp) \(Self.current)",
        ])
        #expect(fixture.lines("guest").contains { $0.contains("brew install xcsift") })
        #expect(fixture.lines("guest").contains("\(temp) sudo -n true"))
        #expect(result.job.stderr.contains("Accessibility"))
        #expect(result.job.stderr.contains("xcslot: vm image: pulling \(Self.ref)"))
    }

    @Test func createPassesTheSourceCPUAndMemory() async throws {
        let fixture = try Fixture()
        let result = try await fixture.run(["create", "--source", "reg/x:beta", "--cpu", "6", "--memory", "12288"])
        #expect(result.status == 0, "\(result.job.stderr)")
        #expect(fixture.lines("calls").contains("pull reg/x:beta"))
        #expect(fixture.lines("calls").contains("set \(Self.current).tmp --cpu 6 --memory 12288"))
    }

    @Test func createIsIdempotent() async throws {
        let fixture = try Fixture(rows: ["local \(Self.current) 85"])
        let result = try await fixture.run(["create"])
        #expect(result.status == 0)
        #expect(result.job.stderr.contains("already exists"))
        #expect(fixture.lines("calls").isEmpty)
    }

    @Test(arguments: ["pull-fails", "set-fails", "brew-fails", "no-sudo", "rename-fails"])
    func aFailureMidWayDeletesTheTemporaryClone(_ failure: String) async throws {
        let fixture = try Fixture()
        try fixture.set(failure)
        let result = try await fixture.run(["create"])
        #expect(result.status == 1, "\(result.job.stderr)")
        #expect(result.job.stderr.contains(" failed: "), "\(result.job.stderr)")
        #expect(!fixture.names.contains { $0.hasPrefix(Self.current) }, "\(fixture.names)")
        #expect(fixture.running.isEmpty)
    }

    @Test func aGuestWithAnotherXcodeIsRefused() async throws {
        let fixture = try Fixture()
        try fixture.set("guest-version", "Xcode 27.1\nBuild version 27B1\n")
        let result = try await fixture.run(["create"])
        #expect(result.status == 1)
        #expect(result.job.stderr.contains("27B1"), "\(result.job.stderr)")
        #expect(fixture.names.isEmpty)
    }

    @Test func aLeftoverTemporaryCloneIsReplaced() async throws {
        let fixture = try Fixture(rows: ["local \(Self.current).tmp 85"])
        let result = try await fixture.run(["create"])
        #expect(result.status == 0, "\(result.job.stderr)")
        #expect(fixture.names == [Self.current])
        #expect(fixture.lines("calls").first == "delete \(Self.current).tmp")
    }

    @Test func tooLittleFreeSpaceRefusesWithTheNumber() async throws {
        let fixture = try Fixture()
        let result = try await fixture.run(["create"], env: ["XCSLOT_VM_FREE_BYTES": "99000000000"])
        #expect(result.status == 1)
        #expect(result.job.stderr.contains("99 GB"), "\(result.job.stderr)")
        #expect(fixture.lines("calls").isEmpty)
    }

    @Test func sigtermDeletesTheTemporaryClone() async throws {
        let fixture = try Fixture()
        try fixture.set("install-blocks")
        let job = try fixture.launch(["create"])
        #expect(await waitFor { fixture.exists("installing") })
        job.signal(SIGTERM)
        let status = await job.wait()
        #expect(status == 128 + SIGTERM, "\(job.stderr)")
        #expect(fixture.names.isEmpty, "\(fixture.names)")
        #expect(fixture.running.isEmpty)
    }

    @Test(arguments: ["create", "update", "delete"])
    func withoutTartTheCommandSaysHowToInstallIt(_ verb: String) async throws {
        let fixture = try Fixture()
        let result = try await fixture.run([verb], env: ["XCSLOT_TART": "/nonexistent/tart"])
        #expect(result.status == 1)
        #expect(result.job.stderr.contains("brew install openai/tools/tart"), "\(result.job.stderr)")
    }

    @Test func updateCreatesTheCurrentImageThenDeletesTheOthers() async throws {
        let fixture = try Fixture(rows: [
            "local xcslot-golden-26A1 80", "local xcslot-golden-25A1.tmp 80", "local xcslot-keep-vm1 80", "local percolator-golden 85",
        ])
        let result = try await fixture.run(["update"])
        #expect(result.status == 0, "\(result.job.stderr)")
        #expect(fixture.names == ["percolator-golden", Self.current, "xcslot-keep-vm1"])
    }

    @Test func updateDeletesNothingWhenTheCreateFails() async throws {
        let fixture = try Fixture(rows: ["local xcslot-golden-26A1 80"])
        try fixture.set("brew-fails")
        let result = try await fixture.run(["update"])
        #expect(result.status == 1)
        #expect(fixture.names == ["xcslot-golden-26A1"])
    }

    @Test func anImageInUseIsKeptByUpdateAndRefusedByDelete() async throws {
        let fixture = try Fixture(rows: ["local \(Self.current) 85", "local xcslot-golden-26A1 80", "local xcslot-golden-26B2 80"])
        let held = try #require(try VMImageLock.acquire(folder: fixture.box.vmImages, image: "xcslot-golden-26A1", shared: true))
        let update = try await fixture.run(["update"])
        #expect(update.status == 0, "\(update.job.stderr)")
        #expect(fixture.names == ["xcslot-golden-26A1", Self.current])
        #expect(update.job.stderr.contains("xcslot-golden-26A1 is in use"))
        let delete = try await fixture.run(["delete", "26A1"])
        #expect(delete.status == 1)
        #expect(fixture.names.contains("xcslot-golden-26A1"))
        held.release()
        #expect(try await fixture.run(["delete", "26A1"]).status == 0)
        #expect(fixture.names == [Self.current])
    }

    /// ADR 0030: one host, one set of Tart images: another home's store (`XCSLOT_HOME`) sees the same locks.
    @Test func theImageLockIsHostLevelWhateverTheStore() async throws {
        let fixture = try Fixture(rows: ["local xcslot-golden-26A1 80"])
        let held = try #require(try VMImageLock.acquire(folder: fixture.box.vmImages, image: "xcslot-golden-26A1", shared: true))
        let other = try fixture.box.makeDir("other-home")
        let refused = try await fixture.run(["delete", "26A1"], env: ["XCSLOT_HOME": other.path])
        #expect(refused.status == 1)
        #expect(refused.job.stderr.contains("is in use"), "\(refused.job.stderr)")
        held.release()
        #expect(!FileManager.default.fileExists(atPath: other.appending(path: "v1/vm-images").path))
        // Where older binaries (one shared store) lock: they and we still exclude each other.
        #expect(VMImageLock.folder(environment: ["XCSLOT_HOME": "/elsewhere"])
            == SlotStore.defaultRoot(environment: [:]).appending(path: "vm-images", directoryHint: .isDirectory))
        #expect(VMImageLock.folder(environment: ["XCSLOT_VM_IMAGES_DIR": "/t/i"]).path == "/t/i")
    }

    @Test func deleteDefaultsToTheCurrentBuild() async throws {
        let fixture = try Fixture(rows: ["local \(Self.current) 85", "local xcslot-golden-26A1 80"])
        let result = try await fixture.run(["delete"])
        #expect(result.status == 0, "\(result.job.stderr)")
        #expect(fixture.names == ["xcslot-golden-26A1"])
        let again = try await fixture.run(["delete"])
        #expect(again.status == 1)
        #expect(again.job.stderr.contains("no image \(Self.current)"), "\(again.job.stderr)")
    }

    @Test func statusReportsTartImagesAndTheCurrentOne() async throws {
        let fixture = try Fixture(rows: ["local \(Self.current) 85", "local xcslot-golden-26A1 80", "OCI reg/x:1 60"])
        let result = try await fixture.run(["status", "--json"])
        #expect(result.status == 0, "\(result.job.stderr)")
        let status = try JSONDecoder().decode(VMImagePlan.Status.self, from: Data(result.job.stdout.utf8))
        #expect(status.tart && status.current)
        #expect(status.tartVersion == "2.33.0")
        #expect(status.images.map(\.build) == ["26A1", "27C5001"])
        #expect(status.currentBuild == "27C5001")
        let text = try await fixture.run(["status"])
        #expect(text.job.stdout.contains("xcslot-golden-26A1") && text.job.stdout.contains("80 GB"), "\(text.job.stdout)")
    }

    @Test func statusWithoutTartSaysSoAndSucceeds() async throws {
        let fixture = try Fixture()
        let result = try await fixture.run(["status", "--json"], env: ["XCSLOT_TART": "/nonexistent/tart"])
        #expect(result.status == 0)
        let status = try JSONDecoder().decode(VMImagePlan.Status.self, from: Data(result.job.stdout.utf8))
        #expect(status == VMImagePlan.Status(tart: false, tartVersion: nil, images: [], current: false, currentBuild: "27C5001"))
    }

    @Test func aTartThatWontStopHasItsProcessKilled() async throws {
        let fixture = try Fixture()
        try fixture.set("stop-fails")
        let result = try await fixture.run(["create"])
        #expect(result.status == 1)
        #expect(result.job.stderr.contains("xcslot: vm image stop failed:"), "\(result.job.stderr)")
        #expect(fixture.names.isEmpty, "\(fixture.names)")
        let pid = try #require(fixture.lines("pids/\(Self.current).tmp").first.flatMap { pid_t($0) })
        #expect(await waitFor { kill(pid, 0) != 0 })
    }

    @Test func anUnreadableXcodeBuildStopsCreateAndDelete() async throws {
        let fixture = try Fixture()
        try fixture.set("host-version", "no Xcode here\n")
        for verb in ["create", "delete"] {
            let result = try await fixture.run([verb])
            #expect(result.status == 1)
            #expect(result.job.stderr.contains("cannot read the Xcode build"), "\(result.job.stderr)")
        }
        #expect(fixture.lines("calls").isEmpty)
    }

    @Test func aVersionWithoutATagNeedsASource() async throws {
        let fixture = try Fixture()
        try fixture.set("host-version", "Xcode 28.0 beta\nBuild version 27C5001\n")
        let refused = try await fixture.run(["create"])
        #expect(refused.status == 1)
        #expect(refused.job.stderr.contains("pass --source"), "\(refused.job.stderr)")
        let named = try await fixture.run(["create", "--source", "reg/x:beta"])
        #expect(named.status == 0, "\(named.job.stderr)")
    }

    @Test func aFailedDeletionIsReported() async throws {
        let fixture = try Fixture(rows: ["local \(Self.current) 85", "local xcslot-golden-26A1 80", "local xcslot-golden-26B2 80"])
        try fixture.set("delete-fails", "xcslot-golden-26A1\n")
        let update = try await fixture.run(["update"])
        #expect(update.status == 1)
        #expect(update.job.stderr.contains("tart delete xcslot-golden-26A1 failed"), "\(update.job.stderr)")
        #expect(fixture.names == ["xcslot-golden-26A1", Self.current], "the others are still deleted")
        let delete = try await fixture.run(["delete", "26A1"])
        #expect(delete.status == 1)
        #expect(delete.job.stderr.contains("tart delete xcslot-golden-26A1 failed"), "\(delete.job.stderr)")
    }

    @Test func aLeftoverThatCannotBeDeletedStopsTheBuild() async throws {
        let fixture = try Fixture(rows: ["local \(Self.current).tmp 85"])
        try fixture.set("delete-fails", "\(Self.current).tmp\n")
        let result = try await fixture.run(["create"])
        #expect(result.status == 1)
        #expect(result.job.stderr.contains("cannot delete the leftover"), "\(result.job.stderr)")
        #expect(!fixture.lines("calls").contains { $0.hasPrefix("pull") })
    }

    @Test func aPulledCopyThatStaysIsOnlyANote() async throws {
        let fixture = try Fixture()
        try fixture.set("delete-fails", "\(Self.ref)\n")
        let result = try await fixture.run(["create"])
        #expect(result.status == 0, "\(result.job.stderr)")
        #expect(result.job.stderr.contains("tart delete \(Self.ref)"), "\(result.job.stderr)")
    }

    @Test func aStoreThatCannotLockNeitherDeletesNorBuilds() async throws {
        let fixture = try Fixture(rows: ["local xcslot-golden-26A1 80"])
        // A file where the lock folder goes.
        try Data().write(to: fixture.box.vmImages)
        let delete = try await fixture.run(["delete", "26A1"])
        #expect(delete.status == 1, "\(delete.job.stderr)")
        let create = try await fixture.run(["create"])
        #expect(create.status == 1)
        #expect(create.job.stderr.contains("xcslot: vm image setup failed:"), "\(create.job.stderr)")
        #expect(fixture.names == ["xcslot-golden-26A1"])
        let update = try Fixture(rows: ["local \(Self.current) 85", "local xcslot-golden-26A1 80"])
        try Data().write(to: update.box.vmImages)
        #expect(try await update.run(["update"]).status == 0)
        #expect(update.names.contains("xcslot-golden-26A1"), "unlockable counts as in use")
    }

    @Test func theStageFindsAnImageBuiltWhileItWaited() async throws {
        let fixture = try Fixture(rows: ["local \(Self.current) 85"])
        let tart = "\(FakeImageTart.directory.path)/tart"
        let result = try await fixture.run(
            ["stage", "--tart", tart, "--build", "27C5001", "--source", Self.ref, "--cpu", "4", "--memory", "8192"]
        )
        #expect(result.status == 0, "\(result.job.stderr)")
        #expect(result.job.stderr.contains("already exists"))
        #expect(fixture.lines("calls").isEmpty)
        #expect(try await fixture.run(["stage"]).status == 64)
    }

    @Test func freeSpaceIsMeasuredWhereTartKeepsItsMachines() async throws {
        let fixture = try Fixture()
        let result = try await fixture.run(
            ["create"], env: ["XCSLOT_VM_FREE_BYTES": "", "TART_HOME": fixture.box.dir.appending(path: "not/yet").path]
        )
        // This Mac's real disk decides which.
        #expect(result.status == 0 || result.job.stderr.contains("xcslot: vm image space failed:"), "\(result.job.stderr)")
    }

    @Test func aKilledBuildsLeftoverIsRemovedBeforeSpaceIsMeasured() async throws {
        let fixture = try Fixture(rows: ["local \(Self.current).tmp 85"])
        let result = try await fixture.run(["create"], env: ["XCSLOT_VM_FREE_BYTES": "1"])
        #expect(result.status == 1)
        #expect(fixture.names.isEmpty, "\(fixture.names)")
    }

    @Test func signalDuringUpdatesDeletionsStopsThem() async throws {
        let fixture = try Fixture(rows: ["local xcslot-golden-26A1 80", "local xcslot-golden-26B2 80"])
        try fixture.set("delete-blocks", "xcslot-golden-26A1\n")
        let job = try fixture.launch(["update"])
        #expect(await waitFor { fixture.exists("deleting") })
        job.signal(SIGTERM)
        // The signal reaches the stage before the blocked delete returns.
        try await Task.sleep(for: .milliseconds(500))
        try fixture.set("go")
        let status = await job.wait()
        #expect(status == 128 + SIGTERM, "\(job.stderr)")
        #expect(fixture.names.contains("xcslot-golden-26B2"), "\(fixture.names)")
    }

    @Test func aRetryAfterAFailedCloneStillDeletesTheEarlierDownloadsDigest() async throws {
        let fixture = try Fixture()
        try fixture.set("clone-fails")
        #expect(try await fixture.run(["create"]).status == 1)
        #expect(fixture.names.contains(Self.ref), "the download is kept")
        try FileManager.default.removeItem(at: fixture.vm.appending(path: "clone-fails"))
        let result = try await fixture.run(["create"])
        #expect(result.status == 0, "\(result.job.stderr)")
        #expect(fixture.names == [Self.current])
    }

    @Test func updateStopsAnOrphanedTemporaryCloneBeforeDeletingIt() async throws {
        let fixture = try Fixture(rows: ["local \(Self.current) 85", "local xcslot-golden-26A1.tmp 80"])
        #expect(try await fixture.run(["update"]).status == 0)
        #expect(fixture.lines("calls") == ["stop xcslot-golden-26A1.tmp --timeout 20", "delete xcslot-golden-26A1.tmp"])
    }

    @Test func aCloneThatCleanupCannotDeleteIsNamed() async throws {
        let fixture = try Fixture()
        try fixture.set("set-fails")
        try fixture.set("delete-fails", "\(Self.current).tmp\n")
        let result = try await fixture.run(["create"])
        #expect(result.status == 1)
        #expect(result.job.stderr.contains("tart delete \(Self.current).tmp"), "\(result.job.stderr)")
    }
}
