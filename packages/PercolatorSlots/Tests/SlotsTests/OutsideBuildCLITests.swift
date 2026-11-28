import Foundation
import Slots
import Testing

/// `xcslot run` beside a build outside the queue (#1009): a real process (perl, run unqueued) holding SQLite's lock bytes
/// of a `build.db`, as `SWBBuildService` does.
@Suite(.timeLimit(.minutes(1)))
struct OutsideBuildCLITests {
    /// Takes `kind` (`F_WRLCK`, `F_RDLCK`, or `none` = only holds the file open) on SQLite's pending-byte range of
    /// `database`, appends `<name>-locked` to the order file and waits for `go-<name>`.
    static func holder(_ box: CLISandbox, _ name: String, database: String, kind: String) throws -> CLIJob {
        try FileManager.default.createDirectory(
            atPath: (database as NSString).deletingLastPathComponent, withIntermediateDirectories: true
        )
        let script = """
        use Fcntl qw(:DEFAULT F_SETLK F_WRLCK F_RDLCK);
        my ($database, $kind, $order, $go, $all, $name) = @ARGV;
        sysopen(my $file, $database, O_RDWR | O_CREAT) or die "open: $!";
        if ($kind ne "none") {
            my $lock = pack("q q l s s", 0x40000000, 512, 0, $kind eq "F_WRLCK" ? F_WRLCK : F_RDLCK, 0);
            fcntl($file, F_SETLK, $lock) or die "lock: $!";
        }
        open(my $log, ">>", $order) or die; print $log "$name-locked\\n"; close $log;
        select(undef, undef, undef, 0.05) until -e $go || -e $all;
        """
        return try box.launch(
            ["run", "--", "/usr/bin/perl", "-e", script, database, kind, box.order.path,
             box.dir.appending(path: "go-\(name)").path, box.dir.appending(path: "go-all").path, name],
            env: ["XCSLOT_DISABLE": "1"]
        )
    }

    @Test(arguments: ["Build/Intermediates.noindex/XCBuildData/build.db", "out/Intermediates.noindex/XCBuildData/build.db", "build.db"])
    func waitsForAnOutsideBuildAndRunsOnRelease(relative: String) async throws {
        let box = try CLISandbox(budget: 2)
        let folder = box.dir.appending(path: "f").path
        let outside = try Self.holder(box, "o", database: folder + "/" + relative, kind: "F_WRLCK")
        #expect(await eventually { box.orderLines() == ["o-locked"] })
        let queued = try box.launch(["run", "--label", "queued", "--"] + box.marker("ran"), env: [BuildState.folderVariable: folder])
        let line = "xcslot: waiting: \(folder) in use by a build outside xcslot (pid \(outside.pid))"
        #expect(await eventually { queued.stderr.contains(line) }, "\(queued.stderr)")
        // It takes no budget: another folder runs.
        #expect(try await box.run(["run", "--"] + box.marker("other"), env: [BuildState.folderVariable: "g"]).status == 0)
        let status = try await box.run(["status"])
        #expect(status.job.stdout.contains("folder in use by a build outside xcslot (pid \(outside.pid))"), "\(status.job.stdout)")
        let json = try await box.run(["status", "--json"])
        #expect(json.job.stdout.contains(#""kind":"outside""#), "\(json.job.stdout)")
        #expect(box.orderLines() == ["o-locked", "other"])

        box.go("o")
        #expect(await outside.wait() == 0)
        #expect(await queued.wait() == 0)
        #expect(box.orderLines() == ["o-locked", "other", "ran"])
        #expect(box.store.history.records().first { $0.label == "queued" }?.folderWait == true)
    }

    @Test(arguments: ["F_RDLCK", "none"])
    func aReaderOrAnIdleOpenDatabaseDoesNotBlock(kind: String) async throws {
        let box = try CLISandbox()
        let folder = box.dir.appending(path: "f").path
        let outside = try Self.holder(box, "o", database: folder + "/build.db", kind: kind)
        #expect(await eventually { box.orderLines() == ["o-locked"] })
        let (status, job) = try await box.run(["run", "--max-wait", "5", "--", "true"], env: [BuildState.folderVariable: folder])
        #expect(status == 0, "\(job.stderr)")
        box.go("o")
        #expect(await outside.wait() == 0)
    }

    @Test func givesUpAtTheMaxWaitAndLeavesTheOutsideBuildRunning() async throws {
        let box = try CLISandbox()
        let folder = box.dir.appending(path: "f").path
        let outside = try Self.holder(box, "o", database: folder + "/build.db", kind: "F_WRLCK")
        #expect(await eventually { box.orderLines() == ["o-locked"] })
        let (status, job) = try await box.run(["run", "--max-wait", "1", "--", "true"], env: [BuildState.folderVariable: folder])
        #expect(status == 75)
        #expect(job.stderr.contains("xcslot: gave up after 1s waiting for \(folder)"), "\(job.stderr)")
        #expect(outside.isRunning)
        box.go("o")
        #expect(await outside.wait() == 0)
    }
}
