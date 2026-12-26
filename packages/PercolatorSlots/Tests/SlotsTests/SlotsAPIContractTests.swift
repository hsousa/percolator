import Foundation
@testable import Slots
@testable import SlotsClient
import Testing

/// The frozen `api: 1` JSON (ADR 0030): `xcslot status --json` and every `watch --json` line. A failing golden here is a
/// contract break: add fields, never rename or retype them (a breaking change is `--api 2`).
@Suite(.timeLimit(.minutes(1))) struct SlotsAPIContractTests {
    static let at = Date(timeIntervalSince1970: 1_800_000_000)
    static let atText = "2027-01-15T08:00:00.000Z"

    static func ticket(
        _ seq: UInt64, label: String, folder: String? = nil, admitted: Bool = false, maxRun: Int? = nil
    ) -> Ticket {
        Ticket(
            seq: seq, pid: Int32(9 + seq), pool: "xcode", weight: 1, project: "p", worktree: "/w/\(label)", label: label,
            command: "xcodebuild \(label)", enqueuedAt: at, admittedAt: admitted ? at : nil, maxRun: maxRun, buildFolder: folder
        )
    }

    /// A running build on `/dd/f`; waiting: one on the same folder, one on a folder an outside build locks, one held by
    /// memory only.
    static let snapshot = StoreSnapshot(
        pools: [
            StoreSnapshot.Pool(
                name: "xcode", budget: 3, running: [ticket(1, label: "a", folder: "/dd/f", admitted: true, maxRun: 3600)],
                waiting: [ticket(2, label: "b", folder: "/dd/f"), ticket(3, label: "c", folder: "/dd/g"), ticket(4, label: "d")],
                priority: Priority(worktree: "/w", until: at.addingTimeInterval(600)), memory: .warn, outsideHolds: ["/dd/g": 99]
            ),
        ],
        devices: [DeviceStatus(udid: "U", holder: DeviceClaim(udid: "U", pid: 10, label: "a", project: "p", worktree: "/w/a", since: at), waiting: [])]
    )

    /// One line, sorted keys, nil fields omitted, ISO 8601 with milliseconds.
    static let golden = [
        #"{"api":1,"devices":[{"holder":{"label":"a","pid":10,"project":"p","since":"%T","worktree":"/w/a"},"udid":"U","waiting":[]}],"#,
        #""kind":"status","pools":[{"budget":3,"memory":"warn","name":"xcode","#,
        #""priority":{"until":"2027-01-15T08:10:00.000Z","worktree":"/w"},"#,
        #""running":[{"admittedAt":"%T","buildFolder":"/dd/f","command":"xcodebuild a","enqueuedAt":"%T","label":"a","maxRun":3600,"#,
        #""pid":10,"pool":"xcode","project":"p","seq":1,"weight":1,"worktree":"/w/a"}],"used":1,"waiting":["#,
        #"{"buildFolder":"/dd/f","command":"xcodebuild b","enqueuedAt":"%T","hold":{"folder":"/dd/f","holder":1,"kind":"folder"},"#,
        #""label":"b","pid":11,"pool":"xcode","position":1,"project":"p","seq":2,"weight":1,"worktree":"/w/b"},"#,
        #"{"buildFolder":"/dd/g","command":"xcodebuild c","enqueuedAt":"%T","hold":{"folder":"/dd/g","kind":"outside","pid":99},"#,
        #""label":"c","pid":12,"pool":"xcode","position":2,"project":"p","seq":3,"weight":1,"worktree":"/w/c"},"#,
        #"{"command":"xcodebuild d","enqueuedAt":"%T","hold":{"kind":"memory","level":"warn"},"#,
        #""label":"d","pid":13,"pool":"xcode","position":3,"project":"p","seq":4,"weight":1,"worktree":"/w/d"}]}]}"#,
    ].joined().replacingOccurrences(of: "%T", with: atText)

    @Test func theStatusDocumentIsPinned() throws {
        let line = try SlotsAPI.line(StatusDocument.make(Self.snapshot, now: Self.at))
        #expect(line == Self.golden)
        let decoded = try SlotsAPI.decoder().decode(SlotsStatus.self, from: Data(line.utf8))
        #expect(decoded == StatusDocument.make(Self.snapshot, now: Self.at))
        #expect(SlotsWatchLine.decode(line) == .status(decoded))
    }

    @Test func holdsAreXcslotsOwnAdmissionAnswers() throws {
        let pool = try #require(StatusDocument.make(Self.snapshot, now: Self.at).pools.first)
        #expect(pool.waiting.map(\.position) == [1, 2, 3])
        #expect(pool.waiting.map(\.hold) == [.folder("/dd/f", holder: 1), .outside("/dd/g", pid: 99), .memory("warn")])
        // Under normal pressure the last one waits on nothing but its place.
        var normal = Self.snapshot
        normal.pools[0].memory = nil
        #expect(StatusDocument.make(normal, now: Self.at).pools[0].waiting.last?.hold == nil)
        #expect(StatusDocument.make(normal, now: Self.at).pools[0].memory == nil)
        // A folder taken by a waiter ahead that gets in first: `next for` it.
        let ahead = StoreSnapshot(pools: [
            StoreSnapshot.Pool(name: "xcode", budget: 2, running: [], waiting: [Self.ticket(5, label: "e", folder: "/dd/h"), Self.ticket(6, label: "f", folder: "/dd/h")]),
        ])
        #expect(StatusDocument.make(ahead, now: Self.at).pools[0].waiting.map(\.hold) == [nil, .folder("/dd/h", holder: 5)])
        #expect(StatusDocument.make(ahead, includeDevices: false).devices == nil)
    }

    @Test func decodingIsLenient() throws {
        let line = #"{"api":1,"future":{"x":1},"pools":[{"name":"xcode","budget":"three","memory":7,"running":[{"seq":1,"pid":2,"pool":"xcode","#
            + #""weight":"heavy","admittedAt":"yesterday","position":-1,"new":true}],"waiting":[{"seq":"bad"},{"seq":3,"pid":4,"pool":"xcode","#
            + #""enqueuedAt":"2027-01-15T08:00:00Z","hold":{"kind":"gpu","level":5,"holder":"x"}},{"seq":5,"pid":6,"pool":"xcode","hold":{}}]},"#
            + #"{"budget":1}],"devices":[{"udid":"U","holder":{"pid":"x"},"waiting":[{"pid":3},7]}]}"#
        guard case .status(let status) = SlotsWatchLine.decode(line) else { Issue.record("expected a status line"); return }
        let pool = try #require(status.pools.first)
        #expect(status.pools.count == 1, "a pool without a name is dropped")
        #expect(pool.budget == 1 && pool.memory == nil && pool.used == 1)
        #expect(pool.running.first?.weight == 1 && pool.running.first?.admittedAt == nil && pool.running.first?.position == nil)
        #expect(pool.waiting.map(\.seq) == [3, 5], "an entry that doesn't decode is dropped")
        #expect(pool.waiting.first?.enqueuedAt == Self.at, "whole-second dates decode")
        #expect(pool.waiting.first?.hold == SlotsStatus.Hold(kind: "gpu"), "an unknown kind is kept, wrong-typed fields read as absent")
        #expect(pool.waiting.last?.hold == nil)
        #expect(status.devices == [SlotsStatus.Device(udid: "U", holder: nil, waiting: [SlotsStatus.Claim(pid: 3, label: "", project: "", worktree: "", since: Date(timeIntervalSince1970: 0))])])
    }

    @Test func watchLinesOfOtherKindsAndVersions() throws {
        #expect(SlotsWatchLine.decode(#"{"api":1,"kind":"unavailable","reason":"pools: Permission denied"}"#)
            == .unavailable(SlotsUnavailable(reason: "pools: Permission denied")))
        #expect(try SlotsAPI.line(SlotsUnavailable(reason: "r")) == #"{"api":1,"kind":"unavailable","reason":"r"}"#)
        // A screen run without a readable date is skipped, never a bad line (the queue stays).
        #expect(SlotsWatchLine.decode(#"{"api":1,"kind":"screenRun","at":"x"}"#) == .other(kind: "screenRun"))
        #expect(SlotsWatchLine.decode(#"{"api":2,"kind":"status","pools":[]}"#) == .unsupported(api: 2))
        #expect(SlotsWatchLine.decode(#"{"api":1,"pools":[]}"#) == .status(SlotsStatus(pools: [])), "no kind = status")
        #expect(SlotsWatchLine.decode(#"{"api":1,"kind":"status"}"#) == .status(SlotsStatus(pools: [])))
        for bad in ["", "not json", "[1]", #"{"kind":"status"}"#, #"{"api":"1"}"#] {
            #expect(SlotsWatchLine.decode(bad) == .malformed, Comment(rawValue: bad))
        }
    }

    @Test func theScreenRunLineIsPinned() throws {
        let event = SlotsScreenRun(at: Self.at)
        let golden = #"{"api":1,"at":"2027-01-15T08:00:00.000Z","kind":"screenRun"}"#
        #expect(try SlotsAPI.line(event) == golden)
        #expect(SlotsWatchLine.decode(golden) == .screenRun(event))
        #expect(SlotsWatchLine.decode(#"{"api":2,"kind":"screenRun","at":"2027-01-15T08:00:00Z"}"#) == .unsupported(api: 2))
    }

    @Test func theShimsDocumentsArePinned() throws {
        let shims = SlotsShims(directory: "/s", shims: [.init(tool: "swift", path: "/s/swift", change: "written")])
        let installed = #"{"api":1,"directory":"/s","kind":"shims","shims":[{"change":"written","path":"/s/swift","tool":"swift"}]}"#
        #expect(try SlotsAPI.line(shims) == installed)
        #expect(SlotsQueueReply<SlotsShims>.decode(Data(installed.utf8), kind: SlotsShims.kind) == .value(shims))
        let removed = SlotsShimsRemoved(directory: "/s", removed: ["/s/swift"])
        let removedLine = #"{"api":1,"directory":"/s","kind":"shimsRemoved","removed":["/s/swift"]}"#
        #expect(try SlotsAPI.line(removed) == removedLine)
        #expect(SlotsQueueReply<SlotsShimsRemoved>.decode(Data(removedLine.utf8), kind: SlotsShimsRemoved.kind) == .value(removed))
        let status = SlotsShimsStatus(directory: "/s", installed: true)
        let statusLine = #"{"api":1,"directory":"/s","installed":true,"kind":"shimsStatus"}"#
        #expect(try SlotsAPI.line(status) == statusLine)
        #expect(SlotsQueueReply<SlotsShimsStatus>.decode(Data(statusLine.utf8), kind: SlotsShimsStatus.kind) == .value(status))
        // Newer writers: unknown fields and a bad entry are dropped; `installed` is required.
        let newer = #"{"api":1,"kind":"shims","new":1,"shims":[7,{"tool":"x","path":"/x"}]}"#
        #expect(SlotsQueueReply<SlotsShims>.decode(Data(newer.utf8), kind: SlotsShims.kind)
            == .value(SlotsShims(directory: "", shims: [.init(tool: "x", path: "/x", change: "")])))
        #expect(SlotsQueueReply<SlotsShimsStatus>.decode(Data(#"{"api":1,"kind":"shimsStatus"}"#.utf8), kind: SlotsShimsStatus.kind) == .malformed)
    }

    @Test func theAPIParses() throws {
        func parse(_ args: [String]) throws -> CLICommand { try CLIParse.parse(args, environment: [:]) }
        #expect(try parse(["status", "--json", "--api", "1"]) == .status(json: true, pool: nil, api: 1))
        #expect(try parse(["status", "--json", "--no-devices"]) == .status(json: true, pool: nil, devices: false))
        #expect(try parse(["watch", "--json"]) == .watch(pool: nil, api: nil, devices: false))
        #expect(try parse(["watch", "--json", "--api", "3", "--pool", "vm", "--devices"]) == .watch(pool: "vm", api: 3, devices: true))
        #expect(try parse(["api"]) == .api(json: false))
        #expect(try parse(["api", "--json"]) == .api(json: true))
        for bad in [["status", "--api", "1"], ["status", "--json", "--api", "0"], ["status", "--devices"], ["watch", "--json", "--no-devices"], ["watch", "--json", "--api", "x"], ["watch"], ["api", "x"]] {
            #expect(throws: UsageError.self, Comment(rawValue: bad.joined(separator: " "))) { try parse(bad) }
        }
    }

    /// `xcode list --json` (ADR 0031): newest first, `betaNumber` only when known.
    @Test func theXcodeListIsPinned() throws {
        let document = SlotsXcodes(xcodes: [
            SlotsXcodes.Xcode(path: "/A/Xcode-beta.app", version: "27.3", build: "27C5050a", beta: true, betaNumber: 2, active: true),
            SlotsXcodes.Xcode(path: "/A/Xcode.app", version: "27.2", build: "27B52", selected: true),
        ])
        let golden = #"{"api":1,"kind":"xcodes","xcodes":[{"active":true,"beta":true,"betaNumber":2,"build":"27C5050a","path":"/A/Xcode-beta.app","#
            + #""selected":false,"version":"27.3"},{"active":false,"beta":false,"build":"27B52","path":"/A/Xcode.app","selected":true,"version":"27.2"}]}"#
        #expect(try SlotsAPI.line(document) == golden)
        #expect(try SlotsAPI.decoder().decode(SlotsXcodes.self, from: Data(golden.utf8)) == document)
        #expect(document.xcodes[1].developerDir == "/A/Xcode.app/Contents/Developer")
    }

    /// An older document (no `betaNumber`/`active`), a newer one (unknown fields, a bad entry): lenient.
    @Test func xcodeListDecodingIsLenient() throws {
        let older = #"{"api":1,"kind":"xcodes","xcodes":[{"path":"/A/X.app","version":"27.2","build":"27B52","beta":false,"selected":true}]}"#
        #expect(try SlotsAPI.decoder().decode(SlotsXcodes.self, from: Data(older.utf8)).xcodes
            == [SlotsXcodes.Xcode(path: "/A/X.app", version: "27.2", build: "27B52", selected: true)])
        let newer = #"{"api":1,"kind":"xcodes","future":[1],"xcodes":[{"version":"1"},7,{"path":"/B.app","version":2,"beta":"yes","#
            + #""betaNumber":"two","runtimes":["iOS 27"],"selected":true}]}"#
        #expect(try SlotsAPI.decoder().decode(SlotsXcodes.self, from: Data(newer.utf8)).xcodes
            == [SlotsXcodes.Xcode(path: "/B.app", version: "", build: "", selected: true)])
        #expect(try SlotsAPI.decoder().decode(SlotsXcodes.self, from: Data(#"{"api":1}"#.utf8)).xcodes.isEmpty)
        #expect(throws: DecodingError.self) { try SlotsAPI.decoder().decode(SlotsXcodes.self, from: Data(#"{"xcodes":[]}"#.utf8)) }
    }

    /// `vm image create|update --json` when the registry has no image of the Xcode (ADR 0031): `tag` null when none maps.
    @Test func theMissingSourceDocumentIsPinned() throws {
        let document = SlotsVMImageSource(
            xcodeVersion: "27.3", xcodeBuild: "27C5050a", beta: true, betaNumber: 2, tag: "27.3-beta-2", repository: "reg/x",
            tags: ["27", "27.2"], hint: "pass --source <ref>"
        )
        let golden = #"{"api":1,"beta":true,"betaNumber":2,"hint":"pass --source <ref>","kind":"vmImageSource","repository":"reg/x","#
            + #""tag":"27.3-beta-2","tags":["27","27.2"],"xcodeBuild":"27C5050a","xcodeVersion":"27.3"}"#
        #expect(try SlotsAPI.line(document) == golden)
        #expect(try SlotsAPI.decoder().decode(SlotsVMImageSource.self, from: Data(golden.utf8)) == document)
        var unmapped = document
        unmapped.tag = nil
        unmapped.betaNumber = nil
        let line = try SlotsAPI.line(unmapped)
        #expect(line.contains(#""tag":null"#) && !line.contains("betaNumber"), "\(line)")
        let lenient = #"{"api":1,"kind":"vmImageSource","tags":["27",3],"tag":7,"future":true}"#
        #expect(try SlotsAPI.decoder().decode(SlotsVMImageSource.self, from: Data(lenient.utf8))
            == SlotsVMImageSource(xcodeVersion: "", xcodeBuild: "", tag: nil, repository: "", tags: ["27"], hint: ""))
    }

    @Test func theXcodeListParses() throws {
        func parse(_ args: [String]) throws -> CLICommand { try CLIParse.parse(args, environment: [:]) }
        #expect(try parse(["xcode", "list"]) == .xcodeList(json: false, api: nil))
        #expect(try parse(["xcode", "list", "--json", "--api", "1"]) == .xcodeList(json: true, api: 1))
        for bad in [["xcode"], ["xcode", "select"], ["xcode", "list", "--api", "1"], ["xcode", "list", "--json", "--api", "0"], ["xcode", "list", "x"]] {
            #expect(throws: UsageError.self, Comment(rawValue: bad.joined(separator: " "))) { try parse(bad) }
        }
    }

    @Test func childLinesSplitOnNewlinesAndAnOversizedOneIsDroppedWhole() {
        var state = XcslotChild.State()
        #expect(XcslotChild.split(&state, Data("a\n\nb".utf8), limit: 4) == ["a"])
        #expect(XcslotChild.split(&state, Data("c\nlong-line".utf8), limit: 4) == ["bc"])
        #expect(XcslotChild.split(&state, Data("-still\nd\n".utf8), limit: 4) == ["d"], "the long line is skipped up to its newline")
        #expect(state.buffer.isEmpty && !state.skipping)
    }

    // MARK: prioritize, cancel (#1058)

    @Test func theQueueDocumentsArePinned() throws {
        let priority = SlotsPrioritized(worktree: "/w", until: Self.at, exclude: ["/w/n"])
        #expect(try SlotsAPI.line(priority)
            == #"{"api":1,"exclude":["/w/n"],"kind":"prioritized","until":"%T","worktree":"/w"}"#.replacingOccurrences(of: "%T", with: Self.atText))
        #expect(try SlotsAPI.line(SlotsCancelled(id: "xcode:3")) == #"{"api":1,"id":"xcode:3","kind":"cancelled"}"#)
        #expect(try SlotsAPI.line(SlotsQueueError(code: .notFound, message: "m")) == #"{"api":1,"code":"notFound","kind":"error","message":"m"}"#)
        #expect(SlotsQueueReply<SlotsPrioritized>.decode(Data(try SlotsAPI.line(priority).utf8), kind: SlotsPrioritized.kind) == .value(priority))
    }

    @Test func queueRepliesDecodeLeniently() throws {
        func reply(_ text: String) -> SlotsQueueReply<SlotsCancelled> { .decode(Data(text.utf8), kind: SlotsCancelled.kind) }
        #expect(reply(#"{"api":1,"kind":"cancelled","future":true}"#) == .value(SlotsCancelled(id: "")))
        #expect(reply(#"{"api":1,"kind":"error","code":"later","message":"m"}"#)
            == .error(SlotsQueueError(code: SlotsQueueError.Code(rawValue: "later"), message: "m")), "an unknown code is kept")
        #expect(reply(#"{"api":1,"kind":"error"}"#) == .error(SlotsQueueError(code: .failed, message: "")))
        #expect(reply(#"{"api":2,"kind":"cancelled"}"#) == .unsupported(api: 2))
        #expect(reply(#"{"api":1,"kind":"prioritized"}"#) == .malformed, "another kind")
        for bad in ["", "garbage", #"{"kind":"cancelled"}"#] { #expect(reply(bad) == .malformed, Comment(rawValue: bad)) }
        #expect(SlotsQueueReply<SlotsPrioritized>.decode(Data(#"{"api":1,"kind":"prioritized"}"#.utf8), kind: SlotsPrioritized.kind) == .malformed)
    }

    // MARK: budget (#1078)

    @Test func theBudgetDocumentIsPinnedAndDecodesLeniently() throws {
        let set = SlotsBudgetSet(pool: "xcode", budget: 4)
        #expect(try SlotsAPI.line(set) == #"{"api":1,"budget":4,"kind":"budget","pool":"xcode"}"#)
        #expect(try SlotsAPI.line(SlotsQueueError(code: .invalidConfig, message: "m"))
            == #"{"api":1,"code":"invalidConfig","kind":"error","message":"m"}"#)
        func reply(_ text: String) -> SlotsQueueReply<SlotsBudgetSet> { .decode(Data(text.utf8), kind: SlotsBudgetSet.kind) }
        #expect(reply(try SlotsAPI.line(set)) == .value(set))
        #expect(reply(#"{"api":1,"kind":"budget","future":true}"#) == .value(SlotsBudgetSet(pool: "", budget: 0)))
    }

    // MARK: follow, timelines (#1059)

    @Test func theFollowLinesArePinned() throws {
        let meta = SlotsTimelineMeta(pool: "xcode", seq: 1, pid: 9, label: "l", command: "c", project: "p", worktree: "/w", enqueuedAt: Self.at)
        let event = SlotsTimelineEvent(at: Self.at, kind: "exit", exit: 2, seconds: 1.5)
        let sample = SlotsTimelineSample(at: Self.at, cpuPercent: 50, footprintBytes: 7, processes: 2)
        let snapshot = SlotsTimelineSnapshot(
            jobID: "xcode:1", meta: meta, events: [event], samples: [sample], lines: ["a"], ended: true, exit: 2, cursor: "1.1.1.0.2.e2")
        #expect(try SlotsAPI.line(snapshot) == (#"{"api":1,"cursor":"1.1.1.0.2.e2","ended":true,"events":[{"at":"%T","exit":2,"kind":"exit","seconds":1.5}],"#
            + #""exit":2,"jobID":"xcode:1","kind":"snapshot","lines":["a"],"meta":{"command":"c","enqueuedAt":"%T","label":"l","pid":9,"pool":"xcode","#
            + #""project":"p","seq":1,"weight":1,"worktree":"/w"},"samples":[{"at":"%T","cpuPercent":50,"footprintBytes":7,"processes":2}]}"#)
            .replacingOccurrences(of: "%T", with: Self.atText))
        let delta = SlotsTimelineDelta(jobID: "xcode:1", lines: ["b"], skipped: true, cursor: "1.0.0.0.4")
        #expect(try SlotsAPI.line(delta)
            == #"{"api":1,"cursor":"1.0.0.0.4","events":[],"jobID":"xcode:1","kind":"delta","lines":["b"],"samples":[],"skipped":true}"#)
        #expect(SlotsFollowLine.decode(try SlotsAPI.line(snapshot)) == .snapshot(snapshot))
        #expect(SlotsFollowLine.decode(try SlotsAPI.line(delta)) == .delta(delta))
        let list = SlotsTimelines(timelines: [.init(jobID: "xcode:1", pool: "xcode", label: "l", endedAt: Self.at, ended: true, exit: 0)])
        #expect(try SlotsAPI.line(list) == (#"{"api":1,"kind":"timelines","timelines":[{"command":"","ended":true,"endedAt":"%T","exit":0,"#
            + #""jobID":"xcode:1","label":"l","pool":"xcode","project":"","worktree":""}]}"#).replacingOccurrences(of: "%T", with: Self.atText))
        let again = SlotsTimelines.Summary(jobID: "a:2", pool: "a", ended: true, exit: 1, rerun: .passed, rerunOf: "a:1")
        #expect(try SlotsAPI.line(SlotsTimelines(timelines: [again])) == #"{"api":1,"kind":"timelines","timelines":[{"command":"","ended":true,"exit":1,"#
            + #""jobID":"a:2","label":"","pool":"a","project":"","rerun":"passed","rerunOf":"a:1","worktree":""}]}"#)
    }

    @Test func followLinesDecodeLeniently() throws {
        #expect(SlotsFollowLine.decode(#"{"api":1,"kind":"delta","jobID":"j","events":[{"at":"%T","kind":"later","future":1},{"kind":"x"}],"#
            .replacingOccurrences(of: "%T", with: Self.atText) + #""samples":"no","lines":[1,"l"],"ended":"yes","future":{}}"#)
            == .delta(SlotsTimelineDelta(jobID: "j", events: [SlotsTimelineEvent(at: Self.at, kind: "later")], lines: ["l"], cursor: "")),
            "a bad entry dropped, a wrong-typed field absent, unknown keys ignored")
        #expect(SlotsFollowLine.decode(#"{"api":1,"kind":"snapshot","jobID":"j","meta":{"pool":"p"}}"#)
            == .snapshot(SlotsTimelineSnapshot(jobID: "j", meta: nil, events: [], samples: [], lines: [], ended: false, cursor: "")))
        #expect(SlotsFollowLine.decode(#"{"api":1,"kind":"error","code":"notFound","message":"m"}"#)
            == .error(SlotsQueueError(code: .notFound, message: "m")))
        #expect(SlotsFollowLine.decode(#"{"api":1,"kind":"later"}"#) == .other(kind: "later"))
        #expect(SlotsFollowLine.decode(#"{"api":2,"kind":"delta"}"#) == .unsupported(api: 2))
        for bad in ["", "garbage", #"{"api":1}"#, #"{"api":1,"kind":"delta"}"#, #"{"kind":"delta","jobID":"j"}"#] {
            #expect(SlotsFollowLine.decode(bad) == .malformed, Comment(rawValue: bad))
        }
        let list = try SlotsAPI.decoder().decode(SlotsTimelines.self, from: Data(#"{"api":1,"timelines":[{"jobID":"a","ended":1,"rerunOf":2,"rerun":"x"},{"pool":"x"}]}"#.utf8))
        #expect(list.timelines == [SlotsTimelines.Summary(jobID: "a", pool: "", ended: false)])
    }

    // MARK: sim (#1060)

    @Test func theSimDocumentsArePinned() throws {
        let sim = SlotsSimList.Sim(
            udid: "U", worktree: "/w", registeredAt: Self.at, name: "ptr-a", lastUsed: Self.at, state: "Shutdown", directory: "/d/U",
            leased: false, gone: false, expired: true)
        let list = SlotsSimList(sims: [sim, SlotsSimList.Sim(udid: "V", worktree: "/v", registeredAt: Self.at)], listed: true)
        #expect(try SlotsAPI.line(list) == (#"{"api":1,"kind":"sims","listed":true,"sims":[{"directory":"/d/U","expired":true,"gone":false,"#
            + #""lastUsed":"%T","leased":false,"name":"ptr-a","registeredAt":"%T","state":"Shutdown","udid":"U","worktree":"/w"},"#
            + #"{"expired":false,"gone":false,"registeredAt":"%T","udid":"V","worktree":"/v"}]}"#).replacingOccurrences(of: "%T", with: Self.atText))
        #expect(try SlotsAPI.line(SlotsSimEnsured(udid: "U", name: "n", created: true)) == #"{"api":1,"created":true,"kind":"sim","name":"n","udid":"U"}"#)
        #expect(try SlotsAPI.line(SlotsSimChanges(deleted: ["A"], failed: [.init(udid: "B", message: "m")]))
            == #"{"api":1,"deleted":["A"],"failed":[{"message":"m","udid":"B"}],"kind":"simChanges","shutDown":[],"skipped":[],"touched":[]}"#)
        #expect(try SlotsAPI.line(SlotsSimImported(added: 2)) == #"{"added":2,"api":1,"kind":"simImport"}"#)
        #expect(try SlotsAPI.line(SlotsSimServicesState(udid: "U", off: ["icloud"], isDefault: false, slimmed: true, written: true, unknownLabels: ["l"]))
            == #"{"api":1,"isDefault":false,"kind":"simServices","off":["icloud"],"slimmed":true,"udid":"U","unknownLabels":["l"],"written":true}"#)
        #expect(try SlotsAPI.line(SlotsSimCheckoutServices(worktree: "/w", off: ["icloud"], isDefault: false))
            == #"{"api":1,"isDefault":false,"kind":"simCheckoutServices","off":["icloud"],"worktree":"/w"}"#)
        let slimmed = SlotsSimList.Sim(udid: "W", worktree: "/w", registeredAt: Self.at, servicesOff: ["pim"])
        #expect(try SlotsAPI.line(SlotsSimList(sims: [slimmed], listed: false)).contains(#""servicesOff":["pim"]"#))
        // #1612: the lease a run holds it by.
        let held = SlotsSimList.Sim(udid: "W", worktree: "/w", registeredAt: Self.at, leased: true, leaseID: "7-1000", leaseQueued: true)
        #expect(try SlotsAPI.line(SlotsSimList(sims: [held], listed: false)).contains(#""leaseID":"7-1000","leaseQueued":true,"leased":true"#))
        #expect(try SlotsAPI.line(SlotsSimError(code: .ownedElsewhere, message: "m", udid: "U", owner: "/o"))
            == #"{"api":1,"code":"ownedElsewhere","kind":"error","message":"m","owner":"/o","udid":"U"}"#)
        let decoded = SlotsSimReply<SlotsSimList>.decode(Data(try SlotsAPI.line(list).utf8), kind: SlotsSimList.kind)
        #expect(decoded == .value(list))
    }

    @Test func simRepliesDecodeLeniently() throws {
        func list(_ text: String) -> SlotsSimReply<SlotsSimList> { .decode(Data(text.utf8), kind: SlotsSimList.kind) }
        guard case .value(let lenient) = list(#"{"api":1,"kind":"sims","future":1,"sims":[{"udid":"U","leased":"maybe","expired":3,"new":{}},{"name":"x"}]}"#)
        else { Issue.record("expected a list"); return }
        #expect(lenient.sims == [SlotsSimList.Sim(udid: "U", worktree: "", registeredAt: Date(timeIntervalSince1970: 0))])
        #expect(!lenient.listed, "no listed = not listed")
        #expect(list(#"{"api":1,"kind":"error","code":"later","message":"m"}"#)
            == .error(SlotsSimError(code: SlotsSimError.Code(rawValue: "later"), message: "m")), "an unknown code is kept")
        #expect(list(#"{"api":1,"kind":"error"}"#) == .error(SlotsSimError(code: .failed, message: "")))
        #expect(list(#"{"api":2,"kind":"sims"}"#) == .unsupported(api: 2))
        #expect(list(#"{"api":1,"kind":"sim","udid":"U"}"#) == .malformed, "another kind")
        for bad in ["", "garbage", #"{"kind":"sims"}"#] { #expect(list(bad) == .malformed, Comment(rawValue: bad)) }
        let changes = SlotsSimReply<SlotsSimChanges>.decode(Data(#"{"api":1,"kind":"simChanges","deleted":["A",7],"failed":[{"udid":"B"},1]}"#.utf8), kind: SlotsSimChanges.kind)
        #expect(changes == .value(SlotsSimChanges(deleted: ["A"], failed: [.init(udid: "B", message: "")])))
        let services = SlotsSimReply<SlotsSimServicesState>.decode(
            Data(#"{"api":1,"kind":"simServices","udid":"U","off":["pim",2],"slimmed":"yes","notApplied":[1,"l"]}"#.utf8), kind: SlotsSimServicesState.kind)
        #expect(services == .value(SlotsSimServicesState(udid: "U", off: ["pim"], isDefault: false, slimmed: false, notApplied: ["l"])))
        let checkout = SlotsSimReply<SlotsSimCheckoutServices>.decode(
            Data(#"{"api":1,"kind":"simCheckoutServices","worktree":"/w","off":["pim",2],"isDefault":"no","new":1}"#.utf8),
            kind: SlotsSimCheckoutServices.kind)
        #expect(checkout == .value(SlotsSimCheckoutServices(worktree: "/w", off: ["pim"], isDefault: false)))
        guard case .value(let older) = list(#"{"api":1,"kind":"sims","sims":[{"udid":"U","servicesOff":"x","leaseID":7,"leaseQueued":"y"}]}"#) else { Issue.record("expected a list"); return }
        #expect(older.sims.first?.servicesOff == nil && older.sims.first?.leaseID == nil && older.sims.first?.leaseQueued == nil)
    }

    @Test func theSimVerbsParse() throws {
        func parse(_ args: [String]) throws -> CLICommand { try CLIParse.parse(["sim"] + args, environment: [:]) }
        #expect(try parse(["list", "--json", "--api", "1", "--inside", "/w", "--gone", "--prefix", "ptr-", "--retention-days", "3"])
            == .simList(json: true, query: SimAPI.Query(inside: "/w", gone: true, prefix: "ptr-", retentionDays: 3), api: 1))
        #expect(try parse(["list", "--json", "--registry"]) == .simList(json: true, query: SimAPI.Query(registryOnly: true), api: nil))
        #expect(try parse(["ensure", "--json", "--private", "--label", "l", "--worktree", "/w"])
            == .simEnsureJSON(SimAPI.EnsureRequest(target: .privateFor(label: "l"), type: nil, worktree: "/w"), api: nil))
        #expect(try parse(["ensure", "--json", "--name", "n", "--type", "t", "--runtime", "27.0"])
            == .simEnsureJSON(SimAPI.EnsureRequest(target: .named("n"), type: "t", runtime: "27.0"), api: nil))
        #expect(try parse(["delete", "--json", "--udid", "A", "--udid", "B"]) == .simDelete(.udids(["A", "B"]), api: nil))
        #expect(try parse(["delete", "--json", "--inside", "/w"]) == .simDelete(.inside("/w"), api: nil))
        #expect(try parse(["delete", "--json", "--gone", "--api", "1"]) == .simDelete(.gone, api: 1))
        #expect(try parse(["expire", "--json", "--prefix", "ptr-", "--delete", "A", "--shutdown", "B", "--shutdown", "C"])
            == .simExpire(SimAPI.ExpireRequest(prefix: "ptr-", delete: .udids(["A"]), shutdown: ["B", "C"]), api: nil))
        #expect(try parse(["expire", "--json", "--delete-expired", "--retention-days", "0"])
            == .simExpire(SimAPI.ExpireRequest(retentionDays: 0, delete: .expired), api: nil))
        #expect(try parse(["import", "--json", "--from", "/s/v1", "--inside", "/a", "--inside", "/b"]) == .simImport(from: "/s/v1", inside: ["/a", "/b"], api: nil))
        #expect(try parse(["services", "U", "--json", "--off", "icloud, pim", "--keep", "pim.mail", "--check"])
            == .simServices(SimAPI.ServicesRequest(udid: "U", change: .set(["icloud": false, "pim": false, "pim.mail": true]), check: true), api: nil))
        #expect(try parse(["services", "U", "--json", "--defaults", "--api", "1"]) == .simServices(SimAPI.ServicesRequest(udid: "U", change: .defaults), api: 1))
        #expect(try parse(["services", "U", "--json"]) == .simServices(SimAPI.ServicesRequest(udid: "U"), api: nil))
        #expect(try parse(["services", "--worktree", "/w", "--json", "--off", "pim", "--keep", "icloud.cloudkit"])
            == .simCheckoutServices(SimAPI.CheckoutServicesRequest(worktree: "/w", change: .set(["pim": false, "icloud.cloudkit": true])), api: nil))
        #expect(try parse(["services", "--worktree", "/w", "--json", "--defaults", "--api", "1"])
            == .simCheckoutServices(SimAPI.CheckoutServicesRequest(worktree: "/w", change: .defaults), api: 1))
        for bad: [String] in [
            ["services", "--worktree"], ["services", "--worktree", "", "--json"], ["services", "--worktree", "/w"],
            ["services", "--worktree", "/w", "--json", "--check"], ["services", "--worktree", "/w", "--json", "--off", "nope"],
            ["list", "--api", "1"], ["list", "--retention-days", "-1"], ["list", "--registry"], ["list", "--prefix", "ptr-"],
            ["list", "--retention-days", "3"], ["ensure", "--private"], ["ensure", "--json", "--private", "--name", "n"],
            ["ensure", "--label", "l", "--name", "n", "--type", "t"], ["ensure", "--json", "--name", "n"], ["ensure", "--api", "1", "--name", "n", "--type", "t"],
            ["delete", "--udid", "A"], ["delete", "--json"], ["delete", "--json", "--gone", "--udid", "A"], ["delete", "--json", "--inside", ""],
            ["expire", "--delete-expired"], ["expire", "--json", "--delete", "A", "--delete-expired"], ["import", "--json", "--inside", "/a"],
            ["import", "--json", "--from", "/s"], ["import", "--from", "/s", "--inside", "/a"],
            ["services", "--json"], ["services", "U"], ["services", "U", "--json", "--off", "nope"], ["services", "U", "--json", "--x"],
            ["services", "U", "--json", "--defaults", "--off", "pim"],
        ] {
            #expect(throws: UsageError.self, Comment(rawValue: bad.joined(separator: " "))) { try parse(bad) }
        }
    }

    // MARK: derived-data (#1221)

    @Test func theDerivedDataDocumentIsPinnedAndDecodesLeniently() throws {
        let changes = SlotsDerivedDataChanges(deleted: ["/dd/A"], failed: [.init(folder: "/dd/B", message: "m")])
        #expect(try SlotsAPI.line(changes) == #"{"api":1,"deleted":["/dd/A"],"failed":[{"folder":"/dd/B","message":"m"}],"kind":"derivedDataChanges"}"#)
        func decode(_ text: String) -> SlotsSimReply<SlotsDerivedDataChanges> { .decode(Data(text.utf8), kind: SlotsDerivedDataChanges.kind) }
        #expect(decode(try SlotsAPI.line(changes)) == .value(changes))
        #expect(decode(#"{"api":1,"kind":"derivedDataChanges","deleted":["/a",3],"failed":[{"folder":"/b"},{}],"new":true}"#)
            == .value(SlotsDerivedDataChanges(deleted: ["/a"], failed: [.init(folder: "/b", message: "")])))
        #expect(decode(#"{"api":1,"kind":"simChanges"}"#) == .malformed)
    }

    @Test func theDerivedDataVerbsParse() throws {
        func parse(_ args: [String]) throws -> CLICommand { try CLIParse.parse(["derived-data"] + args, environment: [:]) }
        #expect(try parse(["delete", "--json", "--inside", "/w"]) == .derivedDataDelete(.inside("/w"), api: nil))
        #expect(try parse(["delete", "--json", "--gone", "--api", "1"]) == .derivedDataDelete(.gone, api: 1))
        for bad: [String] in [
            [], ["list"], ["delete", "--gone"], ["delete", "--json"], ["delete", "--json", "--gone", "--inside", "/w"],
            ["delete", "--json", "--inside", ""], ["delete", "--json", "--gone", "--udid", "A"],
        ] {
            #expect(throws: UsageError.self, Comment(rawValue: bad.joined(separator: " "))) { try parse(bad) }
        }
    }
}
