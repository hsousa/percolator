# 0079. Xcode's test leftovers go by age, and low space means blocks free now

- Status: Accepted
- Issue: #1739, follows #799 (amends 0017)

## Context

Dev Mac 2027-01-01: 67 GB of 2 TB free and no low-space pass. ADR 0017's monitor read the capacity "available for important usage", 213 GB, which counts what macOS might purge. 32 GB were `test-session-systemlogs-*.logarchive` in `/private/var/tmp`, one (~300 MB) per Xcode UI test run, 117 in three days. 137 DerivedData folders held only logs and results: an `-xctestrun` run without `-derivedDataPath` makes a new one each time, with no `info.plist`. Neither names a checkout, so 0017's owner rule can never reach them. Coverage builds past their 3 days stayed because SwiftPM's dependency clones hold `.git`.

## Decision

- Free space is `statfs` blocks available now, for the monitor and for what `disk.usage` shows.
- The ownerless sweep also deletes, whoever ran the tests: this user's log archives of that name untouched for a day, and DerivedData folders with Xcode's `<name>-<28 letters>` name holding nothing but `Logs` and `TestResults`, untouched for three days.
- A `.git` under `<scratch>/checkouts/<package>/`, `<scratch>` holding SwiftPM's `workspace-state.json`, doesn't keep a disposable match.

Rejected: lowering the threshold (purgeable space varies by machine); passing `-derivedDataPath` for the caller in xcslot (moves results a script looks for); recording an owner for these folders (nothing written by Xcode names one, and runs outside xcslot leave them too); any folder without an `info.plist` (caches, a build in progress).

## Consequences

- The monitor acts sooner on a Mac with much purgeable space: free slots may be trashed while Finder still shows room.
- The first deletion by age of something Percolator didn't make. Another kind needs the same: only Xcode's own naming, only output a run makes again, never anything holding a build or an `info.plist`.
- Results of an `-xctestrun` run are gone after three days; pass `-resultBundlePath` to keep them.
