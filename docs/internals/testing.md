# Testing internals

Read before writing a suite with waits, timeouts, child processes or clocks. Invariants: root `AGENTS.md` Rules.

## Time limits (#371, `SuiteTimeLimitGuardTests`)

- Every `@Suite` (and top-level `@Test`; a type holding `@Test`s needs `@Suite`) carries `.timeLimit(...)`, default `.minutes(1)`. Shortest applying limit wins, so a suite's limit >= every limit inside it. Env-gated real-device/benchmark suites `.minutes(5)`+. A test reading the repo runs `.offThePool`, a guard suite `.timeLimit(.minutes(3)), .offThePool`, and lists files only with `LayeringGuardTests.swiftFiles(under:)`, which never enters `.build` (#1554, `SwiftFilesScanTests`).
- Past the limit the task is cancelled; the run ends only once awaited work observes cancellation. Backstop: xcslot exit 124.
- Not cancellable (still hang):
  - `await` on an unstructured `Task`'s `.value`: use `untilCancelled`.
  - a continuation without a cancellation handler.
  - a loop around `try? await sleep`: use `waitFor`.
  - synchronous blocking: locks, semaphores, `waitUntilExit`, blocking `waitpid` (Core tests use `TestProcess.run`/`reapChild`).
- `CancellableWaitGuardTests` (#461, #480, #496) scans for the loop, process-wait and `wait…`-helper-continuation shapes. Uncancellable fake for tests of that path: Client `pauseIgnoringCancellation`.
- No blocking file/process work on the cooperative pool (`BlockingIOGuardTests`).

## Clocks

- Production code with sleeps/timeouts/graces takes `any Clock<Duration>` (default `ContinuousClock()`); tests inject `ManualClock`.
- One `ManualClock` copy per test `Support`; all identical (`ManualClockSyncTests`): edit all copies together.
- Pattern: `await clock.waitForSleepers(n)`, assert `sleeperCount`, `advance(by:)`. Pair every wait with an advance, else the test fails at `.timeLimit`. Never real sleeps for logic. Model: `SimulatorWarmGraceTests`.
- A timer that replaces another (a hold shortened to a grace): `waitForSleeper(dueWithin:)` the new one. `waitForSleepers(n)` can return on the old one before the swap, and the advance then never fires the new one (#1138).

## Wall clock (#774, `WallClockWaitGuardTests`)

- Poll = `waitFor`; negative ("stays false") = `staysFalse(for:)`; any elapsed-time bound >= `TestTiming.prompt` (`TestTiming.swift`).
- "Linear, not quadratic" = thread CPU time (`CLOCK_THREAD_CPUTIME_ID`), best as the ratio of two sizes, never elapsed time: that includes the wait for a core (#1558, `TextLayoutTests`).

## Display asleep (#1687)

- An animated SwiftUI scroll (`withAnimation { proxy.scrollTo }`) never advances in a hosted test while the display sleeps, so the offset stays where it was. The merge queue runs then too. A hosted test waiting for a scroll hosts its view with `.environment(\._accessibilityReduceMotion, true)` (or calls the unanimated path): the scroll jumps, and the test still checks where it ends.
- Check: `pmset displaysleepnow`, then run the suite; `pmset -g log` shows when the display was off.

## Body-run counts in a cold process (#1716)

- AttributeGraph builds a view type's comparison layout in the background, on the process's first use of the type. Until it is ready it compares raw bytes, never calls `==` (also with `.equatable()`), and re-runs bodies whose inputs are equal. A test counting body runs passes after another test used the type and fails alone or first, more often under load.
- Repeat a change the body doesn't show until it re-runs nothing, then count: `WorkspaceBodyRunTests.warmUp`. A longer quiet window doesn't help: nothing compares meanwhile.
- Check: run the one test in a fresh process, several times. `TEST_RUNNER_AG_ASYNC_LAYOUTS=0` (private, diagnosis only) builds the layouts synchronously: a failure that goes away with it is this one.

## Agent state lags its conversation (#1574)

- The runner publishes to the conversation first; the agent's record in the store (`turn`, `effective`, `context`, `unread`) follows. After waiting on the stream, `conversation(of:)` or `isInTurn`, poll the store for a field that update writes, never read it once.
- Comparing two reads of an agent: first wait until its start is recorded (`effective != nil`); `agent.subscribe` fills a missing `effective` from the stored conversation.
- Counting `session.upserted`: `manager.prompt` writes the agent's `title` and `promptedAt` after the turn started, under load even after its end, and the publish window holds quiet changes. Subscribe after `prompt` returned, with `upsertWindow: .zero`, and gate the fake with `#waitfile`, never `#sleep`.
- UI tests: `exists` is not on screen (a keyboard can be parked below the window, #1575); compare frames.
