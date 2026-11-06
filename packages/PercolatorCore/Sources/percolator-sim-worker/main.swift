import Foundation
import PercolatorSimWorkerKit

// percolator-sim-worker <udid> (#288): drives one simulator for percolatord. NDJSON requests on stdin, replies on
// stdout (nothing else may print there); diagnostics go to stderr. Exits 0 at EOF on stdin or on SIGTERM, killing its
// children first (explicit exit: a hung handler is abandoned, not awaited).

// A daemon that died must not kill the process mid-write with SIGPIPE: the write fails and the loop ends.
signal(SIGPIPE, SIG_IGN)

// Before anything dlopens CoreSimulator: replies go to a private dup of stdout, fd 1 now reaches stderr (frameworks print).
let replies = ReplyChannel.standardOutputForReplies()

let ops = WorkerOpTable(resolver: DeveloperDirectory.resolve)
    .withAXSettings(AXSettingsHelper.live())
    .withFramebuffer(IOSurfaceFrameSourceProvider())
    .withRing(IOSurfaceFrameSourceProvider())
    .withHID(SimHIDTransportProvider())
    .withAccessibility(AXTranslatorProvider())
// Children (helper clang, simctl spawn) lead their own process groups, so the daemon's SIGTERM never reaches them:
// kill them on the way out (SIGTERM or EOF), else a mid-compile clang outlives the worker. Frame rings are unlinked too.
let termination = WorkerExit.killChildrenOnTermination()
await WorkerLoop.run(input: .standardInput, output: replies, ops: ops)
WorkerExit.finish(keeping: termination)
