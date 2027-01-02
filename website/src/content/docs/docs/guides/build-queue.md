---
title: Build queue
description: How Percolator keeps parallel agents from overloading your Mac with builds, tests and simulators.
sidebar:
  order: 6
covers:
  - packages/PercolatorSlots/Sources/xcslot/RunCommand.swift
  - packages/PercolatorSlots/Sources/xcslot/ShimCommand.swift
  - packages/PercolatorSlots/Sources/xcslot/StatusCommand.swift
  - packages/PercolatorSlots/Sources/xcslot/TestRerunCommand.swift
  - packages/PercolatorSlots/Sources/Slots/TestExitGuard.swift
  - packages/PercolatorSlots/Sources/Slots/TestReport.swift
  - packages/PercolatorSlots/Sources/xcslot/Watchdog.swift
  - apps/mac/Sources/Shell/FooterBuildQueue.swift
  - apps/mac/Sources/Settings/BuildQueuePane.swift
  - apps/mac/Sources/Settings/SimulatorsPane.swift
  - apps/mac/Sources/Settings/BuildQueuePaneModel.swift
---

The build queue lets only a few Xcode builds and test runs go at a time on a Mac, and makes the rest wait their turn. Without it, several agents start several `xcodebuild` and `swift test` runs at once: the Mac slows to a crawl, tests time out, and simulators fight over the same resources.

The queue is a command-line tool called `xcslot`. Percolator installs and drives it for you.

## How it works

Percolator puts small wrapper scripts for `xcodebuild`, `swift` and `xcrun` first on the `PATH` of every agent and terminal it starts. When an agent runs `xcodebuild test`, the wrapper asks the queue for a place in line. When it is the command's turn, it runs as normal. You see the usual output, and the exit status is the command's own.

The queue works across the whole Mac. Builds from every session and every project share one line, so ten agents in ten worktrees still behave.

While a command waits, it prints a short note to its output saying where it stands. The build queue card in the app shows the same line.

A few details you may notice:

- A test run is split in two. The build runs in the build line, then the tests run in the test line, so a slow test run does not hold up other builds.
- The queue learns how long your builds take and how heavy they are, and uses that to order the line.
- Each build gets a cap on processor cores, so one build cannot take the whole machine.

## Check the queue

The build queue card at the bottom of the sidebar counts what is running and waiting and the simulators that are booted, and names the first two running jobs. It appears while the queue has something to show.

Click the card to open the whole queue. Point at a job to stop it or choose **Run next**. Click a job or a simulator to see its details beside the list, and click it again to hide them. Builds the merge queue runs to check work before landing it are marked **Merge queue** and named after the session being landed. Settings > Build queue > **Recent runs** lists finished runs.

From a terminal that Percolator started, run:

```sh
xcslot status
```

It lists each pool, how much of its budget is in use, and the commands running or waiting.

## Pools and budgets

The queue has separate pools. Each has a budget, the number of things allowed at once.

| Pool | What it limits |
| --- | --- |
| Xcode builds at once | Compiling with `xcodebuild` or `swift`, including the build before a test run, and Swift package tests. |
| Test runs at once | Running `xcodebuild` tests once their build is done, except in virtual machines. The default is 2. |
| UI-test virtual machines at once | Mac UI tests running in throwaway virtual machines. macOS allows no more than 2. |

Change a budget in Settings > Build queue > Limits. The same section sets the processor cores per build. Automatic is the default and works for most Macs.

:::note
A higher budget does not make a build faster. It lets more run together. If your Mac struggles, lower the budget.
:::

## Let a merge go first

If several sessions merge into the same branch, you may want them to take turns. A script can use the queue as a lock: name a pool of your own, and only one command at a time runs in it.

```sh
held=$(mktemp -d)/held
xcslot run --pool myapp-merge --prioritize-worktree --max-idle 0 -- \
  sh -c 'touch "$1"; while [ -e "$1" ] && kill -0 "$2"; do sleep 1; done' lock "$held" $$ &
until [ -e "$held" ]; do kill -0 $! || exit 1; sleep 1; done

# Your turn: rebase, build, test and push here.

rm -f "$held"
```

The lock runs beside your commands, not around them: a build started inside `xcslot run --pool myapp-merge` skips the queue. It ends when you remove the file, when the script exits, or after 60 minutes.

With `--prioritize-worktree`, queued builds and tests from the same checkout go to the front of the line while the lock is held, because every other merge is waiting for it. Commands that are already running are not interrupted, and a job you picked with **Run next** still goes first.

Use it only for work that others wait on. The queue refuses it for ordinary builds and tests, and if every script asks to go first, none does.

## Turning the queue on or off

In Settings > Build queue:

- Queue builds and tests from agents and terminals: on by default. When it is off, agents run `xcodebuild` and `swift` directly.
- Queue builds started outside Percolator: installs the same wrappers in `~/.local/share/xcslot/shims`. Builds you start from your own terminal or another tool join the queue once that folder is first on your `PATH`. Use Remove to undo it.

You can skip the queue for one command by setting `XCSLOT_DISABLE=1` in its environment.

## Test runs that prove nothing

`swift test --filter` and `xcodebuild -only-testing` succeed when nothing matches the name you gave, so a renamed suite passes without running. The queue makes such a run fail with exit code `1` and says which name matched nothing.

Only runs that name tests are checked. A run without a filter still passes when a test target is empty, and so does `-only-testing` with just a target's name. Nothing changes when the output goes to a terminal.

If no match is fine, for example in a script that uses one filter for several packages, set `XCSLOT_ALLOW_NO_TESTS=1` for that command.

## Run failed tests again

Set `XCSLOT_RERUN_FAILED=1` to give failed test suites a second run:

```sh
XCSLOT_RERUN_FAILED=1 swift test
```

If every failed test passes the second time, the command succeeds and prints the flaky tests. `xcslot history` lists them under the run, for every project on your Mac. In **Recent runs**, the first run then says **passed on second run** after its exit code.

The second run happens only when the first one can be trusted. The failure stands after a crash, a build error or a hang, when more than 10 suites failed, or when the second run doesn't show each failed test passing. The queue prints the reason.

It covers Swift Testing with `swift test`, and Swift Testing and XCTest with `xcodebuild`. It does not cover XCTest with `swift test`, UI tests in virtual machines, or runs with code coverage from `swift test`, with several destinations, or with Xcode's own test repetition. With `xcodebuild -quiet`, also pass `-resultBundlePath`. `swift test` needs its output captured, as agents and scripts do. It needs Xcode 27 or later.

## Check that tests really ran

A script that must not trust exit code `0` alone can ask for a report. Set `XCSLOT_TEST_REPORT` to a file:

```sh
XCSLOT_TEST_REPORT=/tmp/tests.jsonl swift test
```

Each test command adds one line of JSON to the file. Create a new file for each check, because lines are only added.

| Key | Meaning |
| --- | --- |
| `proven` | `true` when the command succeeded, every test target that started also finished, and at least one test ran and passed. Tests that passed on a second run count. |
| `reason` | Why `proven` is `false`. |
| `exit` | The command's exit code. |
| `testCount` | How many tests ran. |
| `failedTests` | The tests that failed the first time. |
| `flakyTests` | The tests that failed, then passed on a second run. |

Treat a missing line as a failure: the queue was off, or the run can't be checked. The report works alone or with `XCSLOT_RERUN_FAILED=1`, and has the same limits. `swift test` leaves no record of a target that quits before its first test starts, so the report can't show it. With either one, `swift test` also fails when one of several test targets quits before its tests finish.

## Simulator isolation

When a test run names an iOS simulator, Percolator gives each checkout its own private copy. Sessions never boot, install on or erase each other's simulators.

Private simulators run slimmed down. Background services such as iCloud, Siri and HealthKit stay off to save memory, except the ones your app's entitlements need. If a project needs another one, turn it on in Settings > Simulators > Simulator services, or in a project's settings. See the [simulators section of the browser and simulator guide](/percolator/docs/guides/browser-and-simulator/#ios-simulator-tabs).

Settings > Simulators has these controls:

| Control | Meaning |
| --- | --- |
| Give each session its own simulators | Turns isolation on or off. On by default. |
| Keep at most | The number of booted simulators Percolator keeps. Over it, the least recently used idle ones shut down. Auto is one per 8 GB of memory, at least 4. Off removes the cap. Simulators started outside Percolator count toward it but are never shut down. |
| Shut down idle session simulators after | Minutes a booted simulator sits unused before it is shut down. The default is 20. Enter 0 to never shut them down. |
| Mute simulators during test runs | Private simulators make [no sound while a test run uses them](/percolator/docs/guides/browser-and-simulator/#sound-during-test-runs). On by default. |

Under memory pressure, builds run one at a time, and idle simulators shut down first so builds can run. `xcslot history` shows how long each run was held for memory and what was using it. Booted simulators also show in the queue the card opens, where you can shut one down or keep it.

If a simulator uses at least half of your Mac's processor cores for two minutes, Percolator sends you a notification, whether or not Percolator started it. Click it to open the queue on that simulator, where you can shut it down. Until it calms down, the simulator is marked **High CPU** in the queue, and the card shows a warning sign. Percolator never shuts it down for you. The extra simulators Xcode makes for parallel testing are not checked.

A simulator an agent leaves for you stays booted for 30 minutes after it reports or notifies you.

## Settings keys

These live in your global `~/.percolator/config.json` and apply to the whole Mac. The settings panes write them for you. See the [settings reference](/percolator/docs/reference/settings/#xcslot).

| Key | Type | Default |
| --- | --- | --- |
| `xcslot.shims` | boolean | `true` |
| `xcslot.simIsolation` | boolean | `true` |
| `xcslot.simIdleShutdownMinutes` | number, 0 to 1440 | `20` |
| `xcslot.simBootCap` | number, 0 to 64 | Auto |

## Exit codes you may see

A queued command exits with its own status. A test run can also end with `1` when [no test matched the name you gave](#test-runs-that-prove-nothing). Two codes come from the queue itself:

- `75`: the command gave up waiting for a place in line. Check `xcslot status` to see what is holding the line, then run the command again.
- `124`: the command hung and the queue stopped it. By default a run is stopped after 60 minutes in total or after 10 minutes with no output and no CPU use. Before it kills the run, the queue writes a hang report and prints its path, with the tests that had started and not finished. Read the report to find the stuck test.

If a run waits a long time with nothing in front of it, see [Troubleshooting](/percolator/docs/reference/troubleshooting/#a-build-is-stuck-in-the-queue).
