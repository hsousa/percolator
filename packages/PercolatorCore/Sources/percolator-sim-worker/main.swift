import Foundation
import PercolatorSimWorkerKit

// percolator-sim-worker <udid> (#288): drives one simulator for percolatord. NDJSON requests on stdin, replies and
// `pose` events on stdout (nothing else may print there); diagnostics go to stderr. Exits 0 at EOF on stdin or on
// SIGTERM, killing its children first (explicit exit: a hung handler is abandoned, not awaited).

// A daemon that died must not kill the process mid-write with SIGPIPE: the write fails and the loop ends.
signal(SIGPIPE, SIG_IGN)

// Before anything dlopens CoreSimulator: replies go to a private dup of stdout, fd 1 now reaches stderr (frameworks print).
let replies = ReplyChannel.standardOutputForReplies()
let writer = ReplyWriter(replies)

let udid = CommandLine.arguments.dropFirst().first ?? ""
// One fold state: the frame sources capture its lit screen, HID targets it, the fold ops keep it current.
let fold = FoldState()
fold.poseSink = { writer.emit($0) }
// One `xcode-select` for the whole worker (hello's budget counts it once: `WorkerHello.worstCase`).
let developerDir = DeveloperDirectory.shared
let ops = WorkerOpTable(resolver: developerDir, fold: fold)
    .withAXSettings(AXSettingsHelper.live(developerDir: developerDir))
    .withFramebuffer(IOSurfaceFrameSourceProvider(chooser: fold))
    .withRing(IOSurfaceFrameSourceProvider(chooser: fold))
    .withHID(SimHIDTransportProvider())
    .withPointer(udid: udid)
    .withAccessibility(AXTranslatorProvider())
    .withFold(IOSurfaceFoldScreens(udid: udid, developerDir: developerDir), hinge: GuestHingeSender(developerDir: developerDir),
           poses: GuestLogPoseReader(udid: udid, runner: ProcessCommandRunner(developerDir: developerDir)))
// Children (helper clang, simctl spawn) lead their own process groups, so the daemon's SIGTERM never reaches them:
// kill them on the way out (SIGTERM or EOF), else a mid-compile clang outlives the worker. Frame rings are unlinked too.
let termination = WorkerExit.killChildrenOnTermination()
await WorkerLoop.run(input: .standardInput, output: replies, writer: writer, ops: ops)
WorkerExit.finish(keeping: termination)
