# Panels

Native panels (ADR 0050): a program prints a view tree; Mac and iOS draw it with these components. This part is the
design spec renderers implement; the wire types (#1416), runner (#1417), Mac renderer (#1419), refresh (#1418), actions (#1424) and agent tools (#1426) add their own parts.

Homes: tint rule `PercolatorUI/Panels/PanelTint.swift`, sizes `PanelGeometry` (`\.panelGeometry`: `.mac`, `.touch`),
fixture `Resources/Panels/PanelGallery.json` read through `PanelGallery`. Renderers never use a literal size or colour.

## Wire (#1416)

- The tree is `PanelTree` (PercolatorProtocol `PanelTree.swift`, `PanelComponents.swift`): one Swift type per component
  below, field names as this spec and the gallery write them. Decode is tolerant: a node, toolbar item, form field or
  accessory of an unknown kind, or a known one missing a required field, decodes as `.unknown(kind:raw:)` (the
  placeholder, re-encoded unchanged); a bad list entry is dropped; a bad optional field, unknown role or style, or a tint
  that isn't `#RRGGBB` reads nil. `PanelGalleryTests` decodes every gallery page with only the unknown page's body a
  placeholder.
- A tab is `Surface.panel(PanelTabID)` with its `PanelTab` (panel name, opener's props, toolbar state, each <= 16 KiB of
  JSON, <= 32 tabs) in `Session.panelTabs`; `panel.open` reuses the tab with the same panel and props. Opens in main
  (siblings join each other, `SessionLayout.openingRegion`); `layout.apply` `closeTab` removes it; a load drops tabs the
  layout doesn't place.
- `panel.view` (request and event, full replacement, coalesced per tab) carries the last good tree, `running` and the last
  run's `PanelRunError`. Clients don't mirror it: `DaemonStore.panelViews()` streams it.
- `panel.act` carries a `PanelUserInput` (action with rows, submit, check, move, lazy detail): person only (`PersonOnly`
  `.answer`, tools denied). All `panel.*` need `sub session:<id>` on a remote connection.

## Runner (#1417)

- Bundled (#1433, ADR 0053, `BundledPanels`): folders in `packages/PercolatorCore/BundledPanels`, copied by
  `embed-daemon.sh` into `Contents/Resources/bundled-panels` (found from the daemon's `Contents/Helpers`; debug builds
  fall back to the source tree). At start the daemon mirrors each panel's regular files into
  `<home>/bundled-panels/<name>/` (bytes that differ only, ≤ 32 files of ≤ 1 MiB) and removes every other entry; no
  shipped folder = no bundled root and the home folder removed; a panel that can't be mirrored is
  logged and left out alone. Not watched: only a restart changes them.
- Script runner (`percolator-panels`, `PercolatorPanelsKit`): `run[0] == "percolator-panels"` resolves to the runner beside
  the daemon in `PanelRunner.command`, looked up at each such run (missing = a run failure), for any panel. Commands are
  `posix_spawn`ed into the runner's process group (never Foundation `Process`, which makes each its own group), so the
  daemon's group kill ends them. Argument 1 is the script, inside
  `PERCOLATOR_PANEL_DIR` (absolute or `..` out = exit 64). A fresh JavaScriptCore context per run; `render(input)` (also `const`/arrow, may be `async`
  if it settles synchronously) returns the tree, printed with a trailing newline. Host API: `percolator.run(argv,
  {stdin})`, `percolator.runAll([argv | {argv, stdin, timeout}…])` (parallel, ordered; `timeout` in seconds, then SIGKILL = status 137 for it and what it started, and the call ends even if something still holds its outputs; bare names through `/usr/bin/env`; status 127 not found, 126 couldn't
  start, 128 + n signal n; stdin writes never raise SIGPIPE),
  `percolator.cache.read/write` (plain names ≤ 64 chars in `PERCOLATOR_PANEL_CACHE`; none = null/false), `console.*` to
  stderr. Exit 1 = the script threw or returned no object (message, `file:line`, stack on stderr); 64 usage; 66 unreadable.
- My issues (`my-issues.js`): `gh` exit 127 = install empty state, exit 4 or "gh auth login" = sign-in empty state
  (`terminal.run gh auth login`), else an error with Retry (last stderr line, ≤ 300 chars); This Repo only for a
  github.com `origin`. A lazy detail is the whole tree again plus that row's `detail`, reusing the query's last list
  (`lists.json`, newest 8, no new search: GitHub allows ~30 a minute); a toolbar change reuses a list under 5 minutes
  old, and a filter-only change (same list as the last run, `last-list`) any list. The text filter is local, never sent
  to `gh` (typing reruns the script, debounced), so a list of `LIMIT` issues carries a note saying what was searched (#1692, `cutNote`), an empty result too. Details stay in `details.json` (newest 50, shared
  by every tab) and are reused only when loaded since the list was last fetched (`detailsSince`, compared with the entry's `seq`): setting an issue field doesn't move `updatedAt`, so a refresh loads the selected one again while the client keeps showing it (loaded ones only, stored without
  `actions`, which each run rebuilds from its own props); a list that fails to refetch is dropped; a tree inlines at most 256 KiB of them besides the asked
  one, the rest stay lazy. A detail (#1661) is three calls at once (`detailCommands`): `gh issue view`, the comments, and the
  status with the issue fields (public preview, so alone: a schema change there costs only them, and State says Open or Closed). One of
  them failing shows the rest and isn't cached; `DETAIL_VERSION` drops details an earlier script cached. The comments are a
  detail section; body and comments share `MAX_THREAD` bytes, the latest comments first; one hidden on GitHub (`isMinimized`) shows its reason, never its text. The
  Project view's single-select fields are added per run (`shownDetail`), never cached: other scopes share the detail. A run whose `event.on` is only `workItems` reuses the list however old (#1649); it doesn't restart the interval (`keepsInterval`), or sessions coming and going would hold the fetch off. A row's session is the
  first `context.workItems` entry with its address, compared in lower case: the runner can't reach `isSameItem` (ADR 0053),
  so the daemon filters and orders and `MyIssuesPanelTests` holds the comparison to it.
- My issues, toolbar (#1656): one `source` picker (a scope, `view:<id>`, or `projects` = no view chosen: `defaultView`, or the
  permission's empty state) and one `filters` menu. A tab stored before it has `scope` and `view` instead (`sourceBefore`). Every
  fetch of a list also asks for the views (`viewsCommand`, in parallel); `learnViews` keeps them in `views.json`, shared by every
  tab. The call has a time limit (`VIEWS_TIMEOUT`), or a stalled one would run into the panel's timeout. One that fails never fails the list and keeps the last views; a missing permission forgets them.
- My issues, Project scope (#1650): GraphQL only (`gh project` lists no views and omits issue field values). Speed (#1655):
  100 items with everything took 2.4-5.6 s, so (a) a page is two calls at once, issues and `fieldValues`, joined by item id (a page missing values is read once more, then noted); (b) only what
  the view uses is asked (`pageCommands`: issue type, parent and milestone cost over 1 s a page, an issue field's options ~0.5 s:
  only when it sorts or groups); (c) `first: 100` and `last: 100` run together, joined when both report the same `totalCount` and nothing
  is missing between them, else read on by cursor (GitHub refuses `first` with `before`); (d) the cached `plan` (view id, filter, config, total) lets
  the items be asked for together with the views, and is dropped when the view's filter or config differs. The views call asks the config of
  one view only (every view's costs ~40 points, not 1). At most 3 pages; a failed page fails the list, a partial answer (`data` +
  `errors`, gh exit 1) is used with a note. The filter goes back as
  `items(query:)`, never parsed. The API returns board order, so `FIELD_VALUES` sorts and groups here: a field type
  missing from it is unsupported (a note; sort keys after it are dropped). The API never says a view is grouped by the built-in Type (empty `groupByFields`, #1657) nor whether hierarchy is on (so `hierarchy` is the tab's own toggle). An issue field (Priority) has no `options` on the
  project's field (nor an `issueField`): its values carry them. The cached list is the finished one (sorted, with groups, badges and
  notes), keyed by view, or by repository while none is picked (`defaultView` depends on it: linked project, else same name, else first). Rows and cached details stay within `TREE_BUDGET`: prompts repeat in each row. No `read:project` scope = the `gh auth refresh -s read:project` empty state, toolbar kept.
- My issues, sub-issues (#1662): Project views and This Repo only (`gh search` gives no parents; `gh issue list` does in recent versions only, so This Repo
  is GraphQL). `nest` links issues by `parent` id: a missing parent makes a root that names it, a loop is cut, level 9 and deeper stay on `MAX_DEPTH`.
  Children sort by `order` (the view's sort without its groups). `loadSubIssues` asks only parents with more sub-issues than are here, one round trip a
  level (~2 s), up to `SUB_ISSUES_CALLS` at once of about 100 sub-issues each (`projectItems` x `fieldValues` nears GitHub's 500,000 node limit), at most
  `MAX_SUB_ISSUES` and `SUB_ISSUES_SECONDS`; a failure is a note, but a refresh keeps the older list when that one has them all (`lost`). They are `isLoaded`: not in the badge, hidden when flat, first to go when the
  tree is too large (`fit`). Flat and nested lists are separate
  entries (`cachedList` picks): a flat one shows as `stale` when the toggle goes on. This Repo with a Label also asks for the list without it, for the parents.
- My issues, every scope (#1655): `open`, or a `state` change to a list older than 5 min, prints the cached list with `stale: true`; the
  refresh after it fetches. `refresh-owed` names that list until then, so a run that cut the first one short still says `stale`. A `refresh` whose fetch fails keeps the cached list with a note; missing gh, sign-in and permission states replace it.
- Discovery (`PanelCatalog`): bundled < `<home>/panels` < `<checkout>/.percolator/panels`; a later
  source wins by folder name. Host and bundled panels exist in every session, a project panel only in sessions whose
  checkout holds it. A panel is a real directory (not a symlink) with a valid name; its `panel.json` is read with
  `O_NOFOLLOW`, at most 64 KB. `panel.open` of a name not in scope fails `panelNotFound`.
- `panel.json`: `panelAPI` (1 ... `PanelTree.currentAPI`, else "needs a newer Percolator"), `title`, `run` (list of
  strings, or one string), optional `symbol`, `timeout` (seconds, default 30, capped at 120), `props` (Props below), `refresh` (below), `words` (palette, #1428), `capabilities` (required, #1478: below). Unknown keys are ignored. A bad
  manifest shows as the tab's run error.
- `run[0]`: a bare name runs through `/usr/bin/env` (PATH); an absolute path as is; anything else inside the panel's
  folder (`..` escaping it is refused). Arguments are passed as written; the working directory is the session's
  checkout, so programs find their own files through `PERCOLATOR_PANEL_DIR`.
- Stdin: one JSON object `{event: {kind}, state, props, context}`; `kind` is `open` (first view or open), `state`
  (`panel.setState` changed the values), `reload` (a file changed under a watched panels folder, or the person approved
  the panel) or `refresh` (the panel's own `refresh`: timer, watched path, session event; `on`: the sorted event names when they alone caused it, `PanelRefreshCause`, #1649). `context`: `host`, `project {id, name, path}`, `session {id, name}`, `path` (checkout), `branch`,
  `repo` (the `origin` remote's URL, else the first); with `panel.json` `context` (#1479, `PanelContextState`, unknown
  names ignored and warned): `sessions` (non-archived, newest `lastActivityAt` first, <= 200 + `sessionsTruncated`) and
  `tabs` (effective layout, main/bottom/side, <= 100 + `tabsTruncated`; no selection: per client) and `workItems` (#1649: `Sequence.onWorkItems` of every
  project, `{session, tracker, reference, url}` only, <= 200 + `workItemsTruncated`), stdin only, no env. Environment: the daemon's base environment plus `PERCOLATOR_HOST`,
  `PERCOLATOR_PROJECT`, `PERCOLATOR_PROJECT_ID`, `PERCOLATOR_PROJECT_PATH`, `PERCOLATOR_SESSION_ID`, `PERCOLATOR_PATH`,
  `PERCOLATOR_BRANCH`, `PERCOLATOR_REPO`, `PERCOLATOR_PANEL`, `PERCOLATOR_PANEL_DIR`, `PERCOLATOR_PANEL_CACHE` (the
  panel's own writable folder, `<home>/panel-cache/host|project-<id>/<name>`, 0700). A program never writes into its
  own folder: every change there reruns its tabs (a program that does loops) and changes a project panel's hash.
- Output: exit 0 and one `PanelTree` on stdout (<= 1 MiB) whose `panelAPI` equals the manifest's and that holds no node,
  toolbar item, form field (a button's sheet form included) or accessory that API doesn't define. Anything else is a `PanelRunError` (message, last 4 KB
  of stderr, exit status) over the last good tree. Timeout or cancel kills the process group.
- Trust: a project panel's folder is hashed (`PanelFolderHash`: SHA-256 over every entry's kind, path, mode and bytes
  or symlink target, never following links, `.DS_Store` skipped, <= 2000 entries and 32 MiB). Not equal to
  `Project.trustedPanels[name]`: nothing runs and the view carries `approval {panel, path, hash, changed}` ("Approve to
  run"; `changed` = it was approved at another hash). `panel.trust {sessionID, panel, hash}` (person-approvable like
  `project.setTrust`, tool-denied) re-hashes, stores the hash and reruns that panel's tabs in the project. Approval is
  per project and name, so another checkout with identical bytes is approved too. Revoking the project's trust
  (`project.setTrust` without a hash) clears every approved panel and reruns their tabs into "Approve to run".
- Accepted residuals (as ADR 0007's approved commands: the approval pins the folder, not what it names): `run` arguments
  and a symlink in the folder may name files outside it (the checkout is the working directory), and those can change
  without a new prompt; a change made between the hash check and the spawn runs once before its rerun asks again.
- Hot reload: each tab's panels folders (host and the checkout's) are watched (FSEvents, 0.2 s latency) while a tab
  looked there; any change reruns those tabs (a project panel re-checks its hash first). Closing the tab
  (`layout.apply` `closeTab`), archiving its session (children too) or removing its project cancels its run and drops
  its view and unused watches; daemon stop waits for every program to go and refuses new runs. Views are memory-only: after a
  restart a tab runs again on its next `panel.view`.

### Remote images (#1663, ADR 0071)
- `panel.image{sessionID,tabID,url}` (`PanelService+Images`): only while the tab's last good tree draws Markdown, else `panelActionGone`.
  Order: address (`PanelImageAddress.host(of:)`), the person's permission (`PanelImageHosts`, `EntityTable.panelImageHost`, key `PanelImageKey` =
  scope + panel), cache (64 MB LRU, memory), then one shared fetch per address behind `LookupSlots`. Checked again after each wait and after the fetch: a host taken back answers `notAllowed`, and its loads are cancelled.
- `PanelImageFetcher`: ephemeral session, https, `AddressPolicy.reach` on the address and each redirect (3 at most), size and time caps, the type
  by the bytes; `PanelImagePicture` shrinks stills to `PanelImage.longEdge` (2048 x 2048 pixels in any shape, 8192 px at most, so long screenshots stay readable) and sends a GIF as is up to 8 MiB, else its first frame.
- `images: true` in `panel.json`: before a fetch the program runs with `event` `{kind: "image", url}` outside the tab (no view, verb or last run) and
  prints `{"panelAPI":1,"image":{"url"?,"headers"?}}` (`PanelImageAnswer`). The headers go to that address's host only, are gone for good after a redirect to
  another, and are never logged, stored or sent to a client.
- `panel.setImageHost` (person only) by tab, or by panel and scope from Settings; the panel's tabs get a `panel.view` with the new `imageHosts`.
  `panel.catalog` fills `PanelInfo.imageHosts`; `panel.list`, which tools may ask, doesn't, and a tool's `panel.view` answer is sent without them (`DaemonServer.asSeen`).

## Props (#1486, ADR 0055)

- `props.<name>` = a descriptor `{default, ask, kind, label, help, options}` or, any value but an object, shorthand for a
  plain default (`PanelPropsSpec`, strict; an object without `default` is an error). `kind`: `text`, `textarea`,
  `picker` (needs `options`, 1 ... 100), `toggle`; default `toggle` for a bool, else `text`. Names hold no dot (the last part
  of a settings key), <= 100 characters.
- Value of a run (`PanelManifest.props(saved:own:)`): default < the saved value in force < the tab's own by key; saved
  values are read nearest first (`PanelOverrideSet.savedProps`, order under Settings below). A saved
  value is judged when read (`PanelProp.accepts`), never when written: one that no longer fits counts as unset.
- Saved values: `panels.<panel>.props.<prop>` in a config file (any JSON but null; <= 16 KB per panel), stored and removed
  as the refresh overrides below. A change reruns the open tabs whose values in force it changes (`reload`), hidden ones too: not a tab whose
  project replaces the changed host value.
- `PanelInfo.propFields` = the declared props, `propValues` = their values in force, `props` = the asked ones' only (an app
  from before 218 shows a form for all of `props`). Open… asks only for `ask` props, prefilled,
  and the tab keeps those; a tool's or button's `panel.open` never asks. Agents see values in `panel_list` and can't
  change them (`host.setSetting` and `project.setPanelSetting` are tool-denied).

## Refresh (#1418)

- `refresh` in `panel.json`: a number (the interval, seconds) or `{every, hidden, watch, on}`. `every` is clamped to
  10 s ... 1 day; `hidden` is `backoff` (default), `always` or `paused`; `watch` is <= 16 checkout-relative paths (no
  `..`, not absolute; `.` = the checkout; a folder covers everything under it); `on` lists session events: `git` (the
  session's `GitSummary` changed), `agent` (an agent's turn left `running`), `tabs` (the session's `context.tabs` entries
  changed) and `sessions` (a session of the project differs from its `PanelContextState.digest` as this
  tab's last run was given it, `PanelSessionsGiven`, `lastActivity` excluded; `session.removed` counts, as does any
  change while a run reads them; an archived one it wasn't given is no change), `workItems` (a session's entry differs from what this tab's last run was
  given, `PanelWorkItemsGiven`, in any project; a removed project's count; order alone doesn't); a `context` field
  implies its event; unknown event names are ignored. Any
  other mistake is the manifest's error. No `refresh`: the tab reruns only on open, toolbar changes and panel edits.
- `stale: true` in a tree (#1655, protocol 251) answering `open`, `state`, `reload` or a click (never `reloadDetail`, which clients send after each refresh): the tab shows it and one full refresh
  (`Trigger.refresh(.other)`, no coalescing, hidden or `paused` too) follows. `Entry.owesRefresh` outlives a run that takes
  that refresh over (a filter, a detail's callback), and ends with a full refresh of any outcome or an `open`/`reload` that isn't
  stale. A refresh never asks for another. Dropped from the view like `then`; `panel.check` returns it and runs nothing more.
- Mode and interval in force (#1429): the nearest layer that sets each (order under Settings below), else the manifest's
  `hidden`/`every`, each on its own. An interval override is whole seconds, 10 ... 86400 (a hand-edited one is
  clamped). A change re-plans open tabs from their last run.
- Shown = some connection lists the tab in `session.visible` `panelTabIDs` (`SessionVisibility`; dropped when the
  connection ends). Clients that send none: every tab is hidden. Both apps report through `ViewingWindows.report`.
- `PanelRefreshScheduler` (injected clock): after each run (any outcome; a failure keeps the tree and the timer), the
  next timer is the interval when shown or `always`; hidden `backoff` doubles it per timer run up to 30 min (an
  interval above that stays); `paused` or no interval: none. Watched paths and session events are coalesced over 1 s;
  on a hidden `backoff` tab they only mark it stale; `paused` ignores them. Showing a tab resets the backoff and runs
  it at once when stale or its last run is an interval old, else re-arms for the rest of the interval.
- A background refresh never cancels a run in flight (unlike open, state, reload): it marks the tab and one more run
  follows when that run is over. A project panel waiting for approval, a missing panel or a bad manifest has no timer
  or path watch. Closing the tab, archiving or removing its session, and daemon stop end its timer and path watch.

- Choices (#1569, protocol 238): `choices: true | {dependsOn: [prop]}` on a `text` prop with a string default (<= 32 names, each
  another declared prop); `kind` stays `text`, so older apps show a field. `panel.choices {sessionID | projectID | neither,
  panel, prop, values, ask: {form, number}}` (person only; the scope decides checkout and context: session's checkout, project's root, or the home
  folder with only `host`) runs `PanelService.choices`: event `{kind: choices, prop}`, the form's `values` as the only
  layer over the defaults, output `{panelAPI, options}` (<= 500, unique values) read by `PanelRunner.options`. No view, entry,
  verb or last run. A program's failure is `error` in the answer, a missing approval `approval`; a prop without
  choices is `invalidRequest`. A form's newer question (`ask.number`) ends its older run for that prop (`outsideTabs`).
- Client: `PanelPropChoicesModel` (one per shown form) asks when a row appears and again when the panel, or a value it
  depends on, changes (another folder under the name, or its values); one generation per prop, so an older answer never shows. An
  `approval` answer makes a Settings page list again, which shows Approve. A daemon before 238 = plain field. The
  palette's Open… form never asks.

## Settings (#1429)

- `panel.catalog {projectID?}` lists one scope without running anything: no project = bundled + host panels (the
  winner per name, `shadows` = the bundled one a host panel replaces); a project = only its root checkout's
  `.percolator/panels` (`shadows` = the host or bundled panel it replaces), with `approval` while it waits for one.
  `refresh` = the manifest's interval (as clamped) and hidden mode; `lastRun` = the newest run of a tab or
  `panel.check` of that panel in that scope (stderr, ms, error), memory only, gone with the project.
- `panel.trust {projectID}` approves from Settings like a session's: the root checkout's folder must hash to what was
  shown; a name that isn't a project panel there is `panelNotFound`. Exactly one of `sessionID`/`projectID`.
- Saved settings (ADR 0058, protocol 228) = `panels.<name>.{refresh, every, props}` in three files. Order, each mode,
  interval and prop on its own: `panel.json` < global `config.json` (host and bundled panels only) < `.percolator.json`
  (Shared) < `.percolator.local.json` (User; `Project.userSettings` outside git) < the tab's own props. In a project's files
  a name means the panel in force there.
- `props` in a project's files are trust-gated (one item per panel): unapproved, the next layer's value applies. `refresh`
  and `every` are not. A write from Percolator keeps an approval only when it was honoured before and nothing but the
  written value changed (`SessionManager.repinAllowedExactly`). The value the person
  picks counts as approved in the file it goes to, also when a repo file proposes the same one unapproved. Every writer of a
  project's files or approvals runs through `SessionManager.inFileOrder`.
- Writes: the host's by `host.setSetting` (`panels.refresh|every.<name>`, `panels.props.<name>.<prop>` as wire keys only), a
  project's by `project.setPanelSetting {panel, field, user?, shared?}` (person only, serialized per project). Clients read
  `Project.settings.panels` (`PanelSettingLayers`) and write one side per change (`PanelSettingsPresentation.Level`).
- Form (#1568) = ONE `PanelSettingsForm` for the Settings pages and the tab's sheet. "Save changes to" offers
  `PanelSettingsPresentation.levels` (User; Shared only with project files; This Mac only for host and bundled panels; the
  host's own page: This Mac alone) and starts at User. A row shows the value from the chosen level down (`setting(…)`, THE
  resolution): its source, Reset when that level sets it, the nearest unapproved value as waiting, and the nearer level or
  the tab's own prop that is used instead. A draft left in a field on a level switch goes to the level it was typed at.
- Sheet (#1568, protocol 233) = `PanelSettingsSheetModel`, from the tab's menu or `settings.open`; held by the window, not the
  shared `PanelTabModel`, so only the clicked window shows it. It reads the panel from the session's `panel.list` (a panel only
  in a worktree isn't in `panel.catalog`), whose `refresh` is filled from 233: older daemons get no menu item. Done sends typed
  text and stays open when it wasn't saved (`PanelSettingsDrafts`; a second Done closes); refusals are kept per setting
  (`PanelSettingsFailures`).
- `PanelService` follows `project.upserted` and the host's settings; only tabs whose values in force changed re-plan or rerun.
- A project's page lists its own catalog, then the host's (a second `panel.catalog`) in scope `hostPanel(in:)`: no last run or
  folder (the host's). A host panel its own one replaces is a dimmed row.
- Unset deletes the key and any table left empty. Overrides of panels that no longer exist stay until removed (clients list
  the person's as "Settings for missing panels").

## Customize (#1430)

- `PanelCopy` copies a panel folder into any panels folder: staged as `.<name>.copy-<uuid>` beside its place, hash-checked
  against the source, then `renamex_np(RENAME_EXCL)` (`replacing`: `RENAME_SWAP`, never a moment without the entry). Links
  stay links, a FIFO/socket/device is refused, limits are `PanelFolderHash`'s. #1476 adds targets on top.
- `panel.customize` copies `bundled-panels/<name>` to `<home>/panel-origins/<name>` (the version it came from), then to
  `panels/<name>`: cut short, it leaves an origin nothing uses, never a copy without one. Both folders get the same new id in
  the extended attribute `com.butitworks.percolator.panel-copy` (`PanelCopy.mark(of:)`, no part of `PanelFolderHash`).
- `PanelCustomizer.customization(of:)` compares names and bytes, never modes: no origin with the copy's mark (or one without
  `panel.json`) = `replaced`, equal = `customized`, else `outdated`; nil when no bundled panel has the name. The copy's own
  edits never count.
- Origins are never pruned: one left behind matches no panel made later under the name, a copy that was away (moved, an
  unmounted volume, the Trash) finds it again, and the next Customize of the name replaces it. A folder recreated by a tool
  that drops extended attributes (a git checkout) reads `replaced`.
- `PanelCustomizer` runs one operation at a time (its lock): a copy and its origin change together.
- `panel.compare` = `PanelDiff` origin -> bundled, in memory (no git); its `version` digests the bundled files, and
  `panel.keepCustomized` takes only the version in force (the daemon may have been updated under an open sheet).
- `panel.customize|keepCustomized|resetToBundled` are the person's alone (`PersonOnly.answer`); `panel.compare` only reads.
- `panel.resetToBundled` moves the copy to the Trash (`trashItem`, a fake in tests); a refused Trash
  changes nothing. Customize and reset rerun the panel's tabs themselves: the panels folder may not have existed to be
  watched. Keep Mine only updates `PanelView.customization`.
- Clients offer by `PanelSettingsPresentation.bundledActions`: the host's Settings page (both apps) and the Mac tab's menu (from
  the tab's model, so only once it has shown).

## Actions (#1424)

- Each click is `panel.act` with its `PanelUserInput` and a `key` (the clicked control's id: `panel-action-<owner>-<n>`,
  `panel-check-<row>`, `panel-card-<card>`, `panel-form-<form>`). The daemon accepts it only if the tab's last good tree
  still carries it (enabled action, row, tile, card, submit; a move needs the board's `move`, the card and a droppable
  column), else `panelActionGone`. Panel output never reaches a verb without a click; `panel.act`, `panel.trust`,
  `panel.refresh`, `panel.setState` stay tool-denied.
- Verbs (`PanelCommand.parse`, strict fields; an unknown verb fails "can't run the panel verb"): `session.create`
  (`project` id, else `remote` resolved among the panel host's projects only, else the panel's project; `name`,
  `prompt`, `worktree` (unset: a worktree with `branch`, else the project's default workspace; false with a `branch` is
  refused), `branch`, `provider`, `issue` (an address `WorkItemRecognizer` makes the session's work item, before the prompt's;
  any other is refused before a pick), `autoName` unset = the project's setting for a prompt without `name`/`branch`, sent with an empty name (a name turns auto-naming off); no settings; an existing branch is reused:
  its live session is shown, else a worktree checks it out), `session.open` (`session`, else `branch`: its most recently
  active live session, else a new worktree on it, made when missing), `open.url` (http(s) only; a browser tab under the
  agent gate: the program chose the URL), `open.file` (`path`, `line`, `column` 1-based, column needs line;
  a preview tab with that selection), `panel.open` (`panel`, `props` <= 16 KiB, `region`), `copy` (`text`), `refresh`,
  `settings.open` (no fields; answers `settings`, writes nothing), `callback` (`id` plus any arguments), `terminal.run`, `agent.prompt`, `composer.insert` (below). The daemon runs all
  but `copy` and `settings.open`; `PanelActed.effect` asks the clicking client for `copy`, `settings` (this tab's sheet),
  `show` (a session the click created or opened),
  `pickProject` and `insert`, carried out by the window that was active when the click was sent (`PanelHostActions`).
- `PanelActed.openedTab` (264, #1695): the tab the click opened or showed again by `open.url`, `open.file`, `panel.open`, `terminal.run`
  or a link, itself or as a callback's `then`; nil from an older daemon. The clicking window goes to it
  (`PanelHostActions.showOpened`): iOS through `WorkspaceActions.showOpened`, as `layout.revealed` alone never switches its
  one pane (an agent may have caused it); the Mac sets none, the reveal selects the tab there. The person stays (the tab only
  revealed) when the window left the panel meanwhile, the submit came back with a field `error`, another form in front holds typed
  values or a running submit (`PanelTabModel.formHoldsPerson`), or the tab is closed again.
- `terminal.run` (#1425): `command` (<= 8 KiB, run by the login shell `-c` like a preset's), `terminal` (name <= 64,
  default: the command), `cwd` (workspace-relative or absolute, not confined: the command can `cd` anyway; must exist,
  else `launchFailed`), `close: never|onSuccess`. A terminal belongs to its panel tab and name (`TerminalInfo.panelRun`):
  the same click reruns in it once it exited (scrollback kept, a "run again" marker); while it runs the click shows it
  and fails "still running"; a second click while the first is still starting fails "already starting"; another name
  or tab gets its own; a closed one is made anew. Stored without a preset: Restart is a plain shell and detaches it
  from the button (the next click makes a new terminal), a restore comes back `exited(127)`. `onSuccess` is decided at
  exit by the run that ends (`recordExit`, from its link): it closes the terminal when that run exits 0. It opens
  120x32 in the panel's session (the layout's opening rule) and is revealed. Project/host workspaces (#1412) keep the
  rule: a terminal in the layout holding the tab, at that layout's root.
- `agent.prompt` (`text`) and `composer.insert` (`text`, or `path` through the read scope as `open.file`) reach the
  session's default agent (`panelAgent(of:)`, `Session.defaultAgent`; a later `agent` pick is gated by `panelAPI`). A prompt goes like a typed
  one (queued while a turn runs) and reveals the agent. An insert answers `insert(PanelComposerInsert)`: text, or the
  file copied into the agent's attachment store (unsent, swept like any upload; `O_NOFOLLOW_ANY`, <= `maxFileBytes`) as
  one chip. The client holds it on the window's `AgentSurfaceState` until that agent's surface shows, selects the
  agent's tab, joins it on the same line (`ComposerState.text(appending:)`), focuses the field; never sends. An older
  client drops the effect. Neither these nor `terminal.run` is refused as a `then`: the program printed the button's
  verb too, and its trust is the boundary.
- `pickProject`: a `remote` matching several projects (or none) answers a token; the client's pick (`.pick(token,
  project)`, same key) must be a candidate (any project of the host when none matched; the client offers Clone and
  Add Project first). A token is used once and dies with the tab.
- Callbacks: the program runs with `{kind: callback, id, args, …}` on stdin (`rows`, `form`+`values`, `row`+`value`; a
  move `{card, from, to, index}`; a lazy detail `{kind: detail, row}`, a disabled row's too) and prints one tree,
  optionally with a top-level `then` verb (any of these clicks), run after the tree is stored and never `callback` or
  `refresh`. The answer comes after the run: the client settles details and checks against a tree that came first. Callbacks of a tab run serially in click
  order and are never cancelled (closing the tab ends them); an open, state change, reload or refresh asked meanwhile is
  held and runs after them (one; a refresh never overrides a held trigger).
- `PanelView.acts` (key -> `running | failed(message)`) is daemon state every client draws: busy marks, and a failed
  mark (warning symbol, reason as help and accessibility value) on the button, check, tile or form submit. A new tree
  drops failed entries.
- Capabilities (#1478): `panel.json`'s `capabilities` (required, `[]` = none; <= 32 strings, kept as written, deduped) lists
  the verbs that reach past the panel a click may run (`PanelCommand.Verb.needsCapability`: `session.create|open`,
  `open.url`, `terminal.run`, `agent.prompt`, `composer.insert`); the rest are always allowed. `PanelService.permit`
  refuses any other (a click or a callback's `then`) `invalidRequest` "This panel doesn't declare <verb> in panel.json's
  capabilities", shown as the control's failed mark; the set checked is the manifest of the run that drew the tree
  (`Entry.allowed`). Unknown names are ignored. Only clicks are limited: the program itself runs as the person.
  Re-approval needs nothing new: `panel.json` is in the hashed folder. `PanelApproval`, `PanelInfo` (list, catalog) carry
  `capabilities` as written; clients word them (`PercolatorUI` `PanelCapabilityText`). `PanelTreeCheck.capabilityWarnings`
  (unknown names, undeclared verbs in the tree or its `then`) fills `PanelCheckResult.warnings` and `PanelLastRun.warnings`
  (tab runs and checks).
- Confirmation: `confirm.destructive` (nil = the action's style is `destructive`, `PanelConfirm.isDestructive`) sets the
  confirming button's role; nothing else asks.

## Agent tools (#1426)

- A tool connection may send `panel.list`, `panel.check`, `panel.open` and `panel.view` for its own session only
  (`RequestHandler.allows`); `layout.apply` moves and closes the session's panel tabs (`toolMayApply`). Nothing else.
- `panel.list` (`PanelService.list`): every panel in the session's scope by name, with source, folder, manifest error
  and `needsApproval` (a project panel whose folder hash isn't `trustedPanels[name]`, or can't be hashed).
- `panel.check` (`PanelService.check`): one run outside any tab: same lookup, trust gate, context and runner as a tab's
  run; no entry, view, watch, refresh plan or `acts`. `event` (default `{kind: open}`) must be an object with a string
  `kind`; anything the program does for a callback event is its own code, like a shell run, so an agent whose
  permission mode only reads (`agentOnlyReads`) may check `open`, `state` and `choices` events only. A `choices` event
  answers `options` instead of a tree and isn't the panel's last run. `stop()` cancels and awaits
  checks in flight (`checks`). A printed `then` comes back
  in the tree, never run. An unapproved project panel answers `approval` without running; a bad manifest answers
  `error` (+ `problem: needsNewer`) without running. Timed on the service's clock; stderr tail on success too
  (`PanelRunOutput`). `percolator-mcp` never resends it.
- Pictures (#1427, ADR 0052): `PanelCheckParams.screenshot` asks after a good run only. `PanelRenderers` (owned by
  `PanelService`, reached by `DaemonServer` through `RequestHandling.panelRenderers`) holds the renderers: a welcomed
  connection with `Hello.drawsPanels`, `clientKind == .mac`, not a tool, the person (`typist == .person`) and protocol
  >= `ProtocolVersion.panelRender`. Choice = most recently heard local one, else most recently heard remote one (every
  request bumps it). The ask is a `panel.render` envelope on that connection alone (token, tree, state, clamped size,
  appearance); its `panel.render.answer` (tools denied by `allows`) must come from the same connection with the token,
  once, else `invalidRequest`. Ends at the answer (PNG signature and `maxPNGBytes` checked), the connection closing
  (`disconnected`), 10 s on the service's clock (`timedOut`), cancellation or `stop()`. No retry on another Mac. Any
  failure is `pictureProblem` (one line), never an error of the check.
- Mac side: `PanelPictures.install` (the app, at launch; never the menu bar helper or iOS) sets each `DaemonClient`'s
  drawer and its hello's `drawsPanels`. `PanelPictureRenderer` draws `PanelTabView` over the inert `PanelPictureSource`
  (refuses act, state, trust, refresh; `supports` false) in an off-screen borderless window, `allowsHitTesting(false)`,
  then `cacheDisplay` to PNG, re-clamping the size to `sizeRange`. A connection with no drawer answers an error, and so
  does a `panel.render` this build can't decode (`PanelRender.token(inUndecodable:)`), so the daemon never waits it out.
  MCP drops a picture still over `ScreenshotFitter.hardLimit` after fitting for a "No picture" line.
- `panel_read` = the tab's `PanelTab` (props, state) from the tool's session cache + `panel.view` (a first ask starts
  the tab's first run, like a client's). Outlines (`PanelOutline`) sanitize and quote every program string, cap 400 lines.

## Schema (#1431)

- `PanelSchema` (Core) builds the JSON Schemas of `panel.json` and the view tree from the reading types: enums from
  `allCases`, verbs from `PanelCommand.Verb` (THE verb list; `parse` switches on it), limits from their constants. Objects
  are closed (`additionalProperties: false`: a typo the decoders would ignore fails), except a `callback` verb. A
  button's sheet form is `sheetForm` (no `kind`, as the gallery writes it).
- `PanelSchemaTests`: every object definition's fullest sample decodes as its type (never `.unknown`), re-encodes
  unchanged and has exactly the type's stored properties (Mirror); each optional verb and manifest field changes what
  `parse` returns; the gallery validates but for its unknown page and its deliberate bad tint; the guide's JSON examples
  validate. `SchemaValidator` checks only the keywords it lists and fails a schema using another.
- Copies: the daemon writes `<home>/schemas/*.schema.json` at start when the bytes differ (a failure is logged only);
  `website/public/schemas` is golden (`PERCOLATOR_RECORD_SCHEMAS=1` rewrites it). A tree change = rerun that.

## Renderer (#1419)

- Wire it needs (205): a run stores the manifest's `title`/`symbol` and the tree's `badge` on `PanelTab` (published only
  when changed; a failed run keeps the badge), so a hidden tab and the tab bar draw them; `PanelView.folder` (Reveal
  Source) and `problem` (`notFound`: no such panel in scope, `needsNewer`: manifest `panelAPI` too new; a broken manifest
  is a plain error). `panel.refresh` reruns a tab as `reload` (panel menu Refresh, notice Retry), person only; a daemon
  older than 205 lacks it, so Refresh and Retry are hidden there (`PanelTabModel.canRefresh`).
- `PanelTabModel` (Client, one per tab via `HostScope.panelTabs`, 4 warm): a `panel.view` answer on start and on every
  new link (`linkGeneration`: views live in daemon memory and a tab runs on its next `panel.view`), then this tab's
  events (one arriving after the ask wins over its answer). `notFound`/`invalidRequest` -> unavailable; any other
  failure retries with `Backoff.standard`. Client-only state: selection (pruned to rows in the new tree), collapsed
  sections (seeded from `collapsed`), busy action ids, flipped checks, lazy details (one `detail` act per selection;
  failed when the act fails or the next tree still lacks it; Retry), toolbar edits (search debounced 300 ms; sent as the
  stored state with the edits on top). A new tree or the end of a run (even a failed one keeping the tree) settles
  flipped checks and answered details. Refusals show as a dismissible notice (`panel-notice`).
- ⌘F is the app's Search Panel command (`panelSearchFocused`: a focused panel tab whose toolbar has a search), never a
  window-wide shortcut: Find and Search Transcript keep ⌘F in their tabs. A list header's summary actions act on no row
  (`panel-action-header-<i>`).
- `PanelBodyState` (pure) decides the body: loading, unavailable, Approve to run (`panel-approve`), problem placeholder
  with Remove (`panel-remove`, closes the tab; never automatic), first run failed (error + Retry), tree + run-error
  notice (`panel-run-error`, stderr tail on demand, Retry).
- Grid and board (#1421): selection holds tiles and cards like rows (pruned to ids in the tree). Card moves live in
  `PanelTabModel+Board` over pure `PanelBoardMoves`: the board as shown = the tree's with waiting moves on top; one move
  per card in flight; a failed act removes it (notice), an answered one waits for the next newer tree or the run's end.
  A move's `index` counts `to` without the card (a reorder within a column too). Drag = one `reorderContainer(for:in:)`
  over all columns keyed by `PanelCardDrag` (tab + card, UTType `com.butitworks.percolator.panel-card`, Mac and iOS
  `Info.plist`): another tab's card is ignored; an empty column's dashed area is its own drop destination. A locked
  column can't stop the system's drop highlight: the drop is refused by the model (the card stays).
- A row is one accessibility element (`.combine`): its action buttons aren't separate elements; UI tests run them by
  double-click (the first action) or the context menu.

## iOS (#1422)

- `apps/ios` `PanelTab` holds the tab's `PanelTabModel` through `.whileInWindow` and draws `PanelTabView(chrome:
  .navigationBar)` at `\.panelGeometry = .touch`; Remove closes the tab (`WorkspaceActions.close`). The title menu row
  carries the tab's badge (`WorkspacePresentation.Row.badge`, `PanelTabBadge.text`) on its second line.
- Chrome: the panel publishes its pane bar (`PanelPaneBarChrome`, iOS pane bar in `ui.md`): ⋯ `panel-more` holds
  Select/Done for a multi list and Refresh. iPhone (compact width, `PanelToolbarFold.compact`): segmented controls
  (prominent pickers and placeholders too) stay in the panel's bar, the first search is the navigation bar's `.searchable` (drawer, always
  shown, applied from a background so its coming or going never rebuilds the panel), the first primary button the
  pane bar's (`panel-toolbar-<id>`; while selecting Done takes its place and it leads ⋯), the first menu with a symbol a button of its own beside ⋯ (`PanelCompactToolbar.filter`), every other item ⋯. iPad
  (regular): the in-panel bar as the Mac, plus ⋯.
- Taps: iOS runs no `contextMenu(forSelectionType:)` primary action on a tap outside edit mode, so touch rows take
  their tap (`PanelRowView.onTap`, a button trait) through `PanelListRules.tap`: a row with a detail selects (shown
  in a sheet or beside), one without runs its first action (touch has no double-click); the Mac keeps double-click as
  the primary action.
- A detail in a narrow pane is a native sheet, medium and large (`PanelDetailSheet`, #1587): the actions and Close
  (`panel-detail-close`) are its toolbar. iOS presents nothing from the view under a sheet, so `PanelDialogs` and refusal
  notices have two hosts, the panel and the sheet (`PanelActionRunner.detailSheetShown` picks the live one), and what the app
  shows itself (a session, a sheet) first closes the sheet (`outsideDetailSheet`), as do a link and an action that opens a
  tab (`PanelListRules.opensTab`). A callback or a form's submit closes it only once the answer names an `openedTab` (#1695):
  one that opens nothing, or fails, keeps the sheet and what was typed. A paged board always uses the sheet, also on an
  iPhone on its side. Swiping away typed values asks
  (`PanelSheetSwipe`: UIKit's `presentationControllerDidAttemptToDismiss`, passed on to SwiftUI's own delegate;
  `dismissalConfirmationDialog` of iOS 27 lets the sheet go without asking).
- Multi selection: Select enters edit mode (`PanelActionRunner.selecting`, the list's `editMode`) from an empty
  selection; Done (`panel-select-done`, in the pane bar) or a toolbar button acting on the selection ends it and
  clears the selection. A detail's sheet never opens in edit mode.
- Lists are inset grouped; detail fields stack label over value at compact width.
- Grid and board (#1423): see Board's iOS bullet.
- UI tests: `PanelTabUITests` (iOS), fixture `FixtureSpec.panel`.

## Rules for every component

- Semantic only: a panel names roles, never fonts, sizes, spacing or free colours. Fonts are system text styles
  (title `.headline`, subtitle `.subheadline` secondary, accessories `.callout` secondary, badges `.caption` semibold),
  so Dynamic Type and the Mac's text size setting scale everything.
- Colour comes from two places only: system label/fill colours, and `PanelTint` (a node's tint or role). Selection
  uses the system selection colour; on an emphasized one (a focused list's, `backgroundProminence` increased) row icons,
  badges and failure marks draw in its foreground colour instead (`PanelTint.ink(on:)`), as the system's text does.
- `role` is only ever a colour (badges, icons, detail values, `PanelTint.Role`): `neutral`, `info`, `success`,
  `attention`, `error`, `merged`, each the system colour of the matching status token (`Tokens.swift`) run through the
  tint rule, so contrast holds like any tint. Where both are allowed (icons), `role` wins over `tint`. Buttons and
  actions take a `style` instead: `primary` or `destructive`. A colour is never the only cue: a badge has text, an
  icon has a label.
- Native controls: renderers draw with the platform's own (SwiftUI `List`, `Form`, `Picker`, `.searchable`,
  `.swipeActions`, context menus, `confirmationDialog`); this spec says what goes where, the platform draws it.
- Action verbs and what they do: Actions above.
- Busy: any action button (toolbar, detail, form submit; a row or tile: its mark) whose callback runs shows a small progress view in place
  of its symbol and ignores clicks until the run answers; the rest of the panel stays usable.
- Text never wraps unless noted: one line, tail truncation, the full text in `.help` (Mac) and the accessibility label.
- Every tappable thing is at least `minHitTarget` (44 pt on touch).
- Motion: expand/collapse, inline detail, moved cards and inserted/removed rows animate via
  `Motion.toggle(reduceMotion:)`; a redraw from a new tree animates only rows whose id changed place.
- Ids: renderers set them inside the views (`panel-…`, below); ids come from node ids, never titles or indexes, except
  actions (`panel-action-<owner id>-<n>`, n = position).
- Light/dark: every colour is an appearance pair; screenshot tests run the gallery in both.
- Unknown node or field: a neutral placeholder ("Needs a newer Percolator", symbol `questionmark.square.dashed`,
  id `panel-unknown`) in the node's place; siblings draw normally.

## Tint

One `#RRGGBB` on badges, row/tile/card icons and board column accents; nil or anything else = `PanelTint.neutralHex`.
Per appearance, `PanelTint.pair` gives:

- fill: the tint washed over the background (14 % light, 20 % dark), opaque; behind badges.
- text: the tint, stepped towards black (light) or white (dark) until it reads on the fill at 4.5:1.
- accent: the tint, stepped the same way until it reaches 3:1 on the background; icons and column bars.

The background checked is the hardest surface a panel sits on (`#ECECEC` light, `#2C2C2E` dark). A tint that already
passes stays exactly as given. `PanelTintTests` checks every tint on a 216-colour grid plus presets and extremes.

## Toolbar

- Anatomy: a bar at the top of the panel; leading controls in order, `primary` button last at the trailing edge.
  `spacer` (220, #1494, no fields): the controls after the first one sit at the trailing edge, before the `…` menu
  and primary button (`PanelToolbarFold.layout`); later spacers are ignored, none folds or shows in `…`,
  iPhone ignores them. Older clients draw the unknown mark (no per-peer stripping: harmless).
  Kinds: segmented, picker (menu-style, only its value drawn; its title is the accessibility label and `.help`,
  and names its submenu in a `…` menu; untitled = inline there), menu, search (field), button (symbol + title; icon-only on
  Mac when the bar is narrow, title in `.help`), toggle (button-style, filled when on).
- Menu (260, #1656): holds pickers, toggles and buttons (`PanelToolbarMenu.kinds`); any other kind, a menu too, decodes
  `.unknown`, so the daemon refuses the tree. A picker or toggle in it that states a `default` is a filter: the client counts those away from it
  (`PanelTabModel.activeFilters`; symbol filled + count) and Clear Filters resets them in one `panel.setState`. Folded into `…`,
  that menu's symbol is filled instead. States: `toolbar.menu`, `.menu.active`, `.menu.button`.
- Picker options with a `section` list under that heading by their `shortTitle` (`PanelOptionList`; form and settings pickers ignore
  both); closed, the picker shows `title`. A stored value no longer offered shows the tree's (`PanelTabModel.shownValue`).
- Spacing `toolbarSpacing`, padding `toolbarPadding`. Overflow: controls that don't fit fold into a trailing `…` menu
  from the end, the primary button, search and a `prominent` picker last; before those fold, the picker truncates down to
  `pickerMinWidth` (`PanelToolbarFold.steps`).
- States: disabled (dimmed, no hover, `isEnabled` false), pressed, on/off for toggles, busy (a button whose callback
  runs shows a small progress view in its symbol's place; the bar stays usable).
- Run in flight (#1487, #1539): never in the toolbar (no slot reserved) nor over the content. The tab's icon becomes the
  sidebar's spinner (`TabLoadingIcon`, same room and colour; still under Reduce Motion): the Mac's tab, selected or not,
  and the iOS title menu's icon (iPhone and iPad; a split's half its own; the open menu's rows keep their icons).
  VoiceOver adds "Updating" (Mac: the tab's value; iOS: the title's label). `PanelTabModel.isLoading` = the first load
  (nothing to show yet) or a run the person caused (toolbar change, Refresh, Retry, the Mac tab menu's Refresh) while
  the view is `running`; background runs over a tree or a failed first run never, nor approval, problem or unavailable.
  The person's run ends with a finished view after a running one, a new `updatedAt`/`error` (its running view coalesced
  away), or the request's refusal. Models report to `HostScope.panelLoading` (`PanelLoadingTabs`, one cell per tab),
  which shows a load after 300 ms and ends it at once; only a tab's newest model counts. The tab menu's Refresh goes
  through the shared model (`PanelTabRefresher`), held until the run ends, so a tab never opened spins too; it then goes
  warm only where there is room. A first view that can't be fetched (link down) shows no load until one answers.
- Keyboard: ⌘F focuses search; Esc in search clears it, then leaves it (Mac: `NSSearchField`, with its clear button). Values reach the daemon on change (search
  debounced by the client).
- Ids: `panel-toolbar-<id>`; buttons without id `panel-toolbar-button-<n>`, in a menu `panel-toolbar-<menu>-button-<n>`.
- iPhone: segmented and prominent pickers stay on top under the navigation title; the first menu with a symbol is a button beside `…`; picker, toggles and buttons move into the navigation
  bar's `…` menu; search becomes the navigation bar search field; primary button = trailing bar button. iPad: as Mac.

## List, section, row

- List: one scrolling column; `selection` none, single or multi. Mac `List` inset style; touch inset grouped.
- Header: an optional `header` of up to two nodes, each a detail (a summary strip: title, subtitle, fields; no
  paragraph) or a form (inline add: usually one text field and its submit, laid out on one line when it fits). It
  scrolls with the list above the first section. Ids `panel-header-<n>`.
- Section: optional title (`.headline` small caps none; system section header), footer (`.footnote` secondary),
  `collapsible` with a disclosure button (plain `Button` header, never `DisclosureGroup`), `collapsed` initial state
  kept per client. Empty section: `emptyText` in secondary on one row, or the section hides when it has none.
- Row anatomy: [check] [icon] title / subtitle [badges] / body [accessories] [action mark]. Icon: SF Symbol in an
  `iconSlot` square, accent of its `role` or `tint` (secondary label without either). Title one line; subtitle one
  line secondary; `body` (plain text: a comment, a test message) wraps under them to at most 4 lines in `.body`
  secondary, then truncates (full text in the detail, help and accessibility label); a row with a body always lays
  out stacked.
- Check: `check: {value, action}` draws a leading native checkbox (Mac `.checkbox` toggle, touch a circle that fills),
  before the icon. Clicking it flips it at once and runs its action with the row id; it snaps back if the run fails.
  It never selects the row. Checked rows keep their text as is (the program may restyle them). Id
  `panel-check-<row id>`; Space toggles the selected row's check when the row has no detail.
  Badges: capsules, `badgeHorizontalPadding`/`badgeVerticalPadding`, fill + text from the tint or role. A
  tile or card draws at most `maxBadges` (`PanelGeometry.visibleBadges`), a row as many as fit; the rest are one `+N`
  neutral badge whose help lists them. `+N` is no button: a click on it is the row's.
  Accessories, trailing, `rowSpacing` apart: text, date (relative, "2 d", absolute in help), count (number + optional
  symbol), symbol (with a required `label`), progress (a small ring 0...1; without a `value`, a spinner: running,
  length unknown).
- Layout by row width (`PanelGeometry.rowLayout(width:)`, from `inlineRowMinWidth`: Mac 420, touch 560): `inline`:
  title over the subtitle line, accessories trailing both; `stacked` (iPhone, narrow iPad and Mac regions, any row with
  a body): line 1 title with the first date accessory trailing, line 2 the subtitle line with the other accessories
  trailing (omitted when the row has none of these; accessories that leave the subtitle line less than
  `subtitleMinWidth` go under it), then the body. Every line but the body is one line, so rows with
  the same content share a height whatever their title's length. The icon spans the lines, top-aligned when stacked;
  the action mark stays trailing, centred.
- Subtitle line (#1658, `PanelSubtitleLine`): the subtitle, then the badges right after it, never beside the title;
  without a subtitle, the badges alone. The subtitle shortens to `subtitleMinWidth`, then badges fold into `+N` from the
  end (`PanelListRules.badgesShown`; built up to `badgeLimit`, bounded by the row's width). Badges never truncate, but one
  alone on its line that is wider than it. One `Layout` measures each badge once and stands the undrawn ones far past the clipped
  end (clipping doesn't stop their tooltips); never a `ViewThatFits` over the folds (#1654: a line per fold tried, half a scrolled row's cost).
- Truncation order as width shrinks, either layout: subtitle, then badges fold; the title only on its own
  line. The icon and accessories never shrink; a
  text accessory stops at `accessoryTextMaxWidth`.
- States: selected (system selection; emphasized: Colour rule above), disabled (dimmed, not selectable, no actions),
  loading detail, pressed.
- Actions: never buttons on the row (#1488). Mac: the context menu (`rowActions: .menu`; on a
  multi-selection a submenu per row, `PanelListRules.menuRows`); touch: swipe (first action leading the trailing swipe; a destructive one never full-swipes) and
  the context menu. A `confirm` shows a native alert/confirmation dialog with its title, message and button
  (destructive per `PanelConfirm.isDestructive`); otherwise nothing asks. A running action shows a small spinner at the
  row's trailing edge, a failed one the failure mark with its reason as help (`PanelActMarks.rowStatus`).
- Detail: a row's `detail` is one of detail, form (a reply, an edit), empty, loading or error. It shows when the row is
  selected. `lazyDetail` asks the program on selection: a loading state until it answers, an error with Retry
  if it fails. The same for a board's cards (#1566, see Board).
- Placement (#1587): `PanelListRules.detailPlacement`, drawn by the one `PanelDetailHost`, which keeps the content's identity,
  and so its scrolling, whatever comes and goes. A list splits from `listSplitMinWidth` (Mac 900,
  iPad 700; `splitListWidth`: 40%, 320-480). From `detailSplitMinWidth` (Mac 720) a board has a card floating at its trailing side (`trailingDetailWidth`: 60% up to 840). Narrower: a card covering all but
  `floatingDetailInset` on the Mac, a sheet on touch. A wide list with any detail in it always keeps the split
  (`keepsDetailRoom`), with words in place of the detail (`panel-detail-placeholder`); else it has the whole pane. Covered content is hidden from VoiceOver.
- The floating card is regular glass, as the composer and the palette, under most of the pane's background (a selected row
  behind would tint it), and stays above the content while it leaves (`zIndex`).
  Its bar's controls light up under the Mac's pointer (`PanelBarHover`). The second click of the double-click that opened it is the row's (`PanelSecondClick`).
- Closing (#1660, #1587), one way for all: `PanelActionRunner.closeDetail`, from Close, Esc, a click on the content's empty
  space or a swipe on the sheet; it clears the selection and gives the keys to the list or board. `PanelTabModel.detailClosing` decides: a form
  with typed values asks first (Discard, Keep Editing), one whose submit runs stays. Esc in another form's field (a list
  header's) is that field's (`escapeClosesDetail`). Close and Esc over a covered multi-selection list keep its selection, so a
  ⌘-click can add to it. A click on that row changes no selection, so the native list says nothing: the row takes it
  (`clickClosed`, #1693) and shows the detail again. A native list drops its selection on such a click by itself: when the detail stays, the list
  hears an empty selection for one update (`dropped`), else it shows none.
- Never `withAnimation { model.select(…) }` (#1690). The selection's `willSet` opens an animated transaction, and SwiftUI first
  applies what waits in the plain one: the focus leaves the form's field, which writes its text back, and that redraws the list
  or board while the selection still holds its old value. The change is then lost: the detail and its row stay, though the model
  has no selection. The hosts' `.animation(value: shown != nil)` animates the detail.
- A loaded detail stays shown (and its form's typed values stay) when a later tree leaves it out and says `lazyDetail`
  (whether or not the tree that had it said so), while it is asked for again (`PanelTabModel+Details`, `keptDetail`, rows
  and cards); a failed ask shows the error with Retry and asks no more. A tree that brought another item's detail, lazy
  and missing in the tree before (`detailsGained`), never asks: it answers another client's selection, and two clients
  would redraw the tab for each other forever. A click in a kept detail refused as gone loads it again.
- Asking again is no click: it goes as `reloadDetail` (234), the same `detail` event for the program, and the daemon never
  runs its `then` (ADR 0050). A daemon before 234 is never asked by itself: the kept detail stays, Retry (a click) loads.
- A detail's buttons are keyed by their id and the item (`PanelIDs.actKey`, `panel-action-detail-0@<item>`), so a busy or
  failed mark never shows on the next item's; the view's identity is the item too (scrolling, focus).
- Click and tap (one rule): a click or tap selects the row (selection `none`: does nothing but show the detail, if
  any). Double-click or ↵ runs the row's first action. Touch: a tap on a row with a detail shows it; on a row
  without one it runs the first action; long-press opens the context menu. A tile or card follows the same rule.
- Keyboard: ↑/↓ move selection, ⇧↑/⇧↓ and ⌘-click extend (multi), ↵ runs the row's first action, Space toggles the
  detail, Esc closes it, ⌘⌫ runs a destructive action only through its confirmation. Multi selection: toolbar buttons act on the
  selection (count in their title, "Label 3").
- Accessibility: a row is one element (`.combine`): label = title, subtitle, badges, accessories in order; value =
  selected, then a running or failed action; actions as accessibility custom actions. Ids `panel-section-<id>`, `panel-row-<id>`,
  `panel-action-<row id>-<n>`.
- Nesting (221, #1436): a row's `children` are rows one level under it (at most `PanelRow.maxDepth` = 8 levels with
  the top one; deeper ones dropped on decode; ids unique across the list: a repeat fails the run,
  `PanelTreeCheck.firstRepeatedRow`). Selection never rests on a hidden row: collapsing (or a redraw that hides
  one) moves it to the nearest drawn ancestor, dropped when that one is disabled; ←/→ never select a disabled row.
  `PanelSection.allRows`/`PanelList.allRows` (depth first) is THE walk every lookup, prune and click check uses.
  Drawn from `PanelListRules.outline` (pure): each level indents `outlineIndent` (Mac 16, touch 20); in a section
  with any nesting every row keeps a disclosure column (`disclosureSlot`, at least `minHitTarget`): a chevron
  `Button` on a row with children (never `DisclosureGroup`), empty on a leaf. A row lays out at its own width
  (`layout(of:width:depth:)`), so a deep row stacks sooner. Both row layouts nest the same; a flat list draws as
  before.
- Collapsed: `collapsed` seeds a row with children (nil = expanded); then `PanelTabModel.isCollapsed(_ row:)` keeps the
  person's choice per client by row id, across trees. Collapsing a row whose descendant is selected selects the row
  instead (the detail never shows a hidden row). A leaf ignores `collapsed`.
- Keys (Finder's rule, `PanelListRules.outlineMove`, one selected drawn row): → expands, then selects the first child;
  ← collapses, then selects the parent. A header form's focus keeps the arrows.
- Nested accessibility: still one element per row; the chevron is hidden; value adds Expanded/Collapsed and "level N"
  (`PanelText.outlineValue`, only for nested rows or rows with children); Expand/Collapse is the row's first custom
  action. The agent tools' outline prints children one level under their parent.

## Table

- `table` (265, #1567) = a list (`PanelTable.list`, `PanelNode.rowList`: every lookup of rows goes through it) plus `id`, `columns`, `sort`, `sticky` and rows' `cells`. Not
  SwiftUI's `Table` (no sticky first column, no links or our sort in its headings): `PanelListView(table:)` draws the rows in the same `List`, so
  selection, keys, checks, nesting, menus and details are the list's. `PanelTableSurface` puts the headings over it in a sideways `ScrollView`.
- Columns: `PanelTableRules` (pure, Client) = THE order, visibility, moves, resizes and sort clicks; `PanelTableLayout` their widths and
  places. The title's column is first, never moves or hides. Without a width of its own it takes what is left, at least `tableTitleMinWidth`. The person's
  width for it (`widths["title"]`, at least `tableTitleLeastWidth`, no most) stays whatever the pane has: room is left after the last column, or it scrolls. Dragging
  another column's edge saves the title's width too (`PanelColumnResize.title`): shrinking as that one grows, it would keep the edge from following the pointer. Own widths: the hint, else the widest cell, between a least and a most.
- `sticky` (default 1, 0 = none) = how many columns stay, the title's counted, by place after the person's order. `PanelTableLayout.held` and `rest` are the two parts of
  each row and of the headings. `sticky(wanted:width:geometry:)` holds fewer where they would leave less than a small column; the pane's count is state in `PanelListView`,
  not updated during a resize drag (a heading changing part would end the drag). `PanelTableEdge` = one line and shadow over the whole table where they end, once scrolled.
- Lines between rows are the native list's. Mac: `PanelTableScroller.trimLines` masks AppKit's own views for them (`_NSTableRowSeparatorDrawingView`, by name) where the
  held columns start; without those views the lines only reach the pane's edge. A row's separator guide moved with the scroll costs half a frame more, and a group
  header ignores it. iOS: the guide (`PanelTableLine`).
- Wheel: a mostly sideways gesture over the rows goes to the columns' scroll view whole (`PanelTableScroller.take`, `TranscriptWheelRouting` turned): handed on by the
  rows' own, it stops as the fingers lift and never bounces. No test can send a trackpad's gesture (the UI runner may not post events): check it by hand.
- Sideways: `PanelTablePin` holds the first columns and groups' headers, `PanelTableClip` cuts the columns under them (nothing covers them: a selected
  row's highlight shows whole; its content shape keeps what it hides from taking the title's clicks). Texts of a group are as wide as the pane at most (`PanelTableText`), in steps of 40 pt: exact, a resize costs a fifth more. All read `PanelTableOffset`, set by the outer scroll view: a row asking for its own geometry is NOT told
  of a scroll around its `List`. Only a real wheel shows that (`PanelTabUITests`), never a hosted test. `PanelTableScroller` keeps the rows' scroller in the pane and over
  the rows (beside them, "Show scroll bars: Always", it would move the cells off their headings).
- Header nodes stand above the headings, at most `PanelTableStack.headerPart` of the height, scrolling by themselves.
- Sort: a heading goes ascending, descending, none; another one becomes (or replaces) the second. In the tab's state under the table's id through
  `panel.setState`, so the program reruns and sorts; `[]` = cleared. The program's own `sort` shows lighter while the person chose none.
- Columns the person set: `PanelTab.tables[<table id>]` (`PanelTableColumns`: widths, order, hidden), replaced whole by `panel.setColumns`, person only, never a rerun nor in the
  program's input. Ids the tree lost stay. The model shows an edit at once (`ColumnsEdit`) until the mirror moves on or the daemon refuses it. A
  reopened tab gets them back (`ClosedTab`).
  An older daemon: `canSetColumns` false, no menu entries, moves or resizes.
- Row: one line: [disclosure] [check] [icon] title, subtitle, then a cell per column. A cell: `value`, then `badges`; with an `action` a link (`PanelCellLink`), alone in taking a click.
- Detail: floats over the table as over a board, never beside it. The table is laid out in what it leaves (`PanelUncoveredLayout`), so every column scrolls into sight.
- Narrow touch panes (`tableMinWidth` 560): `PanelTableLook.rows` turns cells into a list's rows (texts join the subtitle, badges the badges,
  dates, counts and progress the accessories, cell actions the row's menu), in the order sorted, without hidden columns. A tap never runs a cell's action.
  Cell actions keep the cell's key there (`PanelActionKeys`), so one still running shows on both forms and never starts twice.
- iPad: headings sort, their menu shows and hides columns; no moves or resizes (`tableHeadingsDrag`). Rows have no swipes (they would fight the sideways scroll).
- Accessibility: a row is one element, each cell read after its heading; cell actions are custom actions, the cells themselves hidden. A heading's value is its sort;
  its actions hide, move and resize. Ids `panel-heading-<column>`, `panel-cell-<row>-<column>`.
- The run fails on a repeated column id or a table and toolbar control sharing an id (`PanelTreeCheck.tableProblem`).
- At rest a row is two drawings, its title's and its cells' (`PanelDrawnTableTitle`, `PanelDrawnCells`); cells with an action stay views.

## Detail

- Anatomy: title (`.title3`), subtitle, label/value fields in a two-column grid (labels trailing-aligned secondary on
  Mac, stacked on iPhone), a paragraph (selectable, wraps; plain text unless `markdown` says otherwise).
- Actions and window controls: a glass bar at the top trailing corner (`PanelDetailBarView`), everything else scrolling under
  it; the title shares its line while both fit (`PanelDetailBar.sharesLine`). `PanelDetailBar.layout` (pure): the first primary action
  (else the first not destructive) with its title, then up to two with a symbol as icons by width, the rest in ⋯
  (`panel-detail-more`); then Expand (`panel-detail-expand`, a wide board's card only: covers the board until the detail
  closes, never saved) and Close. Loading, error and form details have the window controls only; a form's buttons stay under
  its fields. A list header's summary keeps its actions as buttons, last. A long title is cut to what the others leave
  (`titledWidth`). Pictures draw the capsules on a plain fill (`\.panelPicture`): a capture leaves glass out.
- Field value may carry a role (coloured text via `PanelTint`, plus its text), `monospaced`, or `format: date`.
- `monospaced: true` draws the paragraph in the monospaced system font, no wrapping, scrolling sideways, on a
  secondary fill (stack traces, a diff hunk, a short log tail). Long logs belong in `terminal.run` or a browser tab.
- Panel Markdown is `AgentMarkdown.Style.verbatim`, parsed into its own cache (`MarkdownParses.panels`): a line break in a
  paragraph stays, `--`, `...` and quotes stay as written (a bare URL would break). A redrawn text keeps the previous
  blocks until it is parsed (`PanelMarkdownPrevious`): no skeleton, no lost scroll position.
- `markdown: true` (253, #1659) draws the paragraph with `PanelMarkdown` (it wins over `monospaced`; ignored in a list
  header, which has no paragraph). The text is other people's: raw HTML is text but for `<img>`, remote images are below. A text cut anywhere draws: an open code block ends at the end, half a table is
  a table or its source. An older app shows the source.
- A link click is `panel.act` `link(url)`, never the system's open: web addresses only (the client sends no other, the
  daemon refuses it), only while the last good tree has a detail with Markdown text (its own or an entry's), and then exactly the panel's own
  `open.url` (its capability, a browser tab behind the agent gate). The daemon has no Markdown parser, so it doesn't check that the
  text holds that link; `panel.act` is person only. On the Mac a hovered link's address shows in the detail's bubble.
- Remote images (259, #1663, ADR 0071): the parser makes each http(s) image and `<img>` (`HTMLImageTag`: `src`, `alt`, `width`, `height`)
  a `.remoteImage` block at its paragraph's indent; in a heading, table or emphasis it stays a link. `PanelRemoteImage` draws it when
  the view has `imageHosts` (nil = older daemon: links). `PanelTabModel+Images` holds one `PanelImageEntry` per address: asked once a view
  shows it (`onScrollVisibilityChange`), kept across refreshes, 48 MB of data at most (what is on screen stays), 4 asked
  at a time (`maxImageLoads`; one scrolled past before its turn isn't asked), asked again on a new link when the old one dropped it, and with
  the next run's view after `panelActionGone` (a restarted daemon has no tree yet). Decoded pictures: `PanelImagePictures` (96 MB). States: box with Always Load, spinner, Try Again or the
  reason; the loaded picture never larger than its pixels, `PanelImageSize`; the box takes the room the tag or an earlier picture says.
  A click opens `ImageViewerSheet`, or follows the link the image is. A GIF loops while seen (`PanelImagePlayer`), with Play/Pause instead
  under Reduce Motion or with animated images off. Pictures (`panel_check`) have no allowed host. Ids `panel-image[-place|-retry|-play]-<url>`, `panel-image-allow-<host>`.
- `sections` (255, #1661) under the paragraph, for anything a detail lists: comments, reviews, steps. A section: title (`.headline`),
  `note` (secondary, plain), then a bordered card per entry: icon, title and absolute date on a line, badges, and its text drawn as the
  detail's (`PanelParagraph`: Markdown, monospaced or plain). An entry has no actions. Section ids unique in the detail, entry ids in the section: a repeat fails the run (`PanelTreeCheck.firstRepeatedDetailId`). Past 30 entries a section is lazy (`perf.md`). A list header draws none; an older app leaves them out.
- Pictures parse Markdown at once (`markdownParsesOnMiss`), so none is taken of the skeleton.
- Padding `detailPadding`; content capped at `ContentWidth.statePanel` × 2 and leading-aligned in wide panes.
- States: loading (the loading node in its place), error (error node with Retry).
- Ids `panel-detail`, `panel-detail-field-<n>`, `panel-detail-section-<id>`, `panel-detail-entry-<id>`, `panel-action-detail-<n>`.

## Form

- Anatomy: optional title, fields in order, a submit button (prominent, trailing) and optional cancel (clears to the
  tree's values). Mac `Form` grouped style, capped at `formMaxWidth`; touch inset grouped. A list header's form is an
  inline add (`PanelFormRules.layout`): fields and submit in one row.
- Fields: text (one line), textarea (grows to 6 lines, then scrolls), picker (menu), segmented, toggle, date (206: value
  `yyyy-MM-dd`, Gregorian, as that local day; with `time: true` an ISO 8601 date and time written with the local offset;
  either form reads in both kinds, `PanelFormDates`). A value that doesn't read counts as empty (and is sent as `null`).
  An empty date shows a button (its `placeholder`, else "Add Date") that sets today/now; a set optional date has a Clear button
  (`panel-field-clear-<id>`). Each field: label, placeholder, `help` (footnote under it), `required` (label gets a
  trailing `*`, accessibility "required"; submit is disabled until every required field has a value), `disabled`,
  `error` (red footnote under the field, an error border (`fieldCornerRadius`) and accessibility hint; the first errored
  field takes focus after a submit's answer).
- Sheet (206): a button (toolbar, row, detail, empty state) may carry `form` instead of (or beside) `action`: a click
  opens that form in a sheet with fresh values and runs nothing; Cancel or Esc closes it. A form's own submit must have
  an `action` (else the form is the placeholder) and its `form` is ignored.
- Values (`PanelTabModel+Forms`): typed values live in the client by form (`PanelFormKey`: id plus the submit's action,
  so rows sharing a form id keep their own) and field id until a submit; a redraw keeps them for fields whose id stays. Submit sends every known field (text kinds `""` when empty, toggle `false`, date
  `null`) as `panel.act` `submit` under the person's click, with the submit's `confirm` first. While it runs the fields
  are disabled and submit shows progress. Then the next newer tree decides: a field with `error` keeps the values (and
  the sheet open, drawn from the tree's copy of the form) and takes focus; a clean tree, or the form gone, clears the
  values and closes the sheet (also when the run's tree arrives before the act's answer). A refused act or a failed run
  keeps everything (the notice says why). A submit that opened a tab, without a field `error`,
  closes its sheet at once (#1695). A sheet can't be
  swiped away while its submit runs.
- Keyboard: Tab/⇧Tab between fields, ↵ submits from a one-line field, ⌘↵ from anywhere in the form, Esc cancels; ⌘↵
  and Esc belong to a sheet's form or the form holding focus only. In a row's or card's detail Esc closes the detail
  instead, asking before typed values go (Detail). Space in a focused field types (the list's Space
  toggle waits, `PanelTabModel.editingForm`).
- Ids `panel-form-<id>`, `panel-field-<id>`, `panel-submit`, `panel-cancel`.

## Drawn at rest (Mac, #1673)

- A row, tile or card at rest is ONE drawing (`PanelDrawnRow`/`Tile`/`Card` through `PanelPen`), not a view per badge, text and icon: most of a
  scrolled frame's cost (`perf.md`). A card's icon and title stay views (the title wraps).
- The views stay the definition of the look and draw a selected row, a busy or failed tile or card, right to left, and
  what `PanelDrawn.draws` refuses: text outside Latin, line breaks, emoji (fallback fonts can be taller), progress and
  unknown accessories, text accessories that share their line's room.
- A change to a view's look goes in `PanelPen` too: `PanelDrawnContentTests` compares both pixel by pixel, size included.
- Tooltips: the item's title shows wherever the pointer is on it, with views too (its `.help` hides those of its badges
  and accessories), so a drawing loses none.
- Resizing (#1676): a step's width reaches no row, card or list body. No panel view keeps it as state (that costs a second pass per step): `Layout`s size the split, the floating card and the uncovered board;
  lists and boards keep `wide` (room for a detail), rows `PanelRowRoom` (how deep rows draw inline, a coarse
  bound for badges). `PanelResolved` keeps an item's resolved texts and icons until the item, the appearance, the font, the scale or the
  clock changes. A row drawn at a second width draws in parts from then on (title, subtitle line, accessories): only a part
  too narrow for all it holds draws again, during a divider's drag (`\.panesResizing`) only every 16 pt, each row at its own widths
  (`PanelRowPartsLayout`). A stacked row draws only where its height can't depend on its width: no body, and room for sure for its
  accessories beside the subtitle (`PanelDrawn.draws(stacked:)`). `PanelResizeTests` counts all of it through `\.panelProbe`.
- A drag also costs what isn't in sight (#1696): AppKit keeps about as many of a `List`'s rows ready beyond its edges as it shows, and lays each out per
  step. `PanelListOverdraw`, behind the list, has its table prepare only the visible rows while a divider or the window's edge moves; AppKit
  prepares the rest again when it scrolls. A window that isn't on a screen prepares none, so tests see it through a recording table.
- A detail's plain texts and its Markdown's prose (`PanelStepped`; prose by `\.stepsProse`) wrap again every 16 pt of a divider's drag, each at its own
  widths, never past their room, and take their room when it ends; one whose room stays as before the drag (a column at its cap) never moves. Nothing
  with a fill or a border steps (code, tables, images, monospaced text): its edge would jump.
- Relative dates read `\.panelNow`, renewed every minute by the panel's one `PanelClock` (its schedule's start is fixed: from the
  current time it would renew at every update).

## Grid

- Tiles in an adaptive grid (`gridTileMinWidth`, `gridSpacing`), each a rounded card (`tileCornerRadius`, secondary
  system fill): icon (accent, large symbol) top-leading, badges top-trailing, title (two lines, then truncates),
  subtitle (one line). Every line keeps its space when empty, so a grid's tiles share one height. Click, double-click
  and tap follow the row rule (List: Click and tap); all actions are in the
  context menu.
- States: hover (lifted fill), selected (accent border), pressed, disabled.
- Keyboard: arrows move, ↵ first action. Ids `panel-tile-<id>`.

## Board

- Columns side by side (Mac `boardColumnWidth`, `boardColumnSpacing`, scrolling sideways); each: an accent bar
  (`columnAccentHeight`, the column tint's accent), title + card count, `limit` shown as "3/2" in `attention` when over,
  cards stacked (`cardSpacing`) in a `LazyVStack` (#1654: SwiftUI updates every built card on each scrolled frame; #1673: so does a reorder container inside the scroll view, so it stands around it). Empty column: `emptyText` in secondary in a dashed drop area.
- Card: like a tile but full column width, `cardPadding`, `cardCornerRadius`: icon, title (three lines), subtitle,
  badges, accessories.
- Detail (234, #1566): a card takes `detail`/`lazyDetail` as a row (the `detail` event's `row` is the card's id; a grid
  tile's are ignored). Placed as a list's (List, Placement), but floating when wide: the board's scroll view then ends where the
  card starts, its columns still drawing behind (`PanelBoardReveal`), so the selected card scrolls in sight clear of it. The tap closing it sits on the scroll content, at least as large as the pane: the native scroll view swallows
  clicks beside its content. Space hides and shows it. Selection and detail survive a move (both go by card id).
  The board's keys sit on the board alone, never on the detail (its form types). `PanelClosedDetail`: a click
  on the card or another selection opens a detail Space closed; where details are sheets, arrows only select (Space or a tap
  opens). A repeated card id fails the run when one of the cards has a detail;
  without one, a repeat in the same column draws once.
- Moving: drag a card onto a column (or between cards) sends the board's `move` callback with card, from, to and index;
  the card moves at once and snaps back if the run fails. `droppable: false` columns refuse drops (the card stays; a lock in the header).
  Keyboard: arrows between cards, ⌥⌘←/→ move to the next droppable column; every card has "Move to…" in its menu.
- iOS (#1423, `PanelGeometry.boardLayout(compact:)`): compact width pages, one column per page under a native column
  picker (`panel-board-picker`, segmented up to 4, menu beyond; `PanelBoardPages`: the shown column is client-only,
  kept across trees by id, a gone one shows the column now at its place); regular width (iPad) draws columns at
  `boardColumnWidth`. A long-press lifts a card (`draggable`, iOS 26: `reorderable` needs 27; always attached, so a card's view never
  changes as `canMove` flips: the model refuses a locked, disabled or moving card's drop); arrows, ⌥⌘←/→ and ↵ work
  in pages too (iPad keyboard); a drop on a card
  lands before it, on a column's tail or empty area at its end (`PanelBoardDrop`: another tab's cards ignored). The
  picker's segments take no drops (a native Picker can't): another column on iPhone is "Move to…", always there.
  A tap on a card with a detail shows it; else a tap on a tile or card runs its first action, else selects
  (`PanelBoardRules.tap`); no double-tap gesture.
- Ids `panel-column-<id>`, `panel-card-<id>`.

## Empty, loading, error

- As a body or a detail. Empty: `ContentUnavailableView` (symbol, title, message, optional action button) with
  `emptyStateFill()`, capped at `ContentWidth.statePanel`. Loading: a centred `DelayedProgressView` with an optional
  title. Error: `exclamationmark.triangle` in `statusError`, title, message (selectable), Retry when `retry` is set
  (reruns the last event).
- A failed run of the program is not this node: the daemon keeps the last tree and the renderer shows a notice above it.
- Ids `panel-empty`, `panel-loading`, `panel-error`, `panel-retry`.

## Root badge

The tree's `badge` (text plus a role or tint) draws on the panel's tab like other tab badges (count style, capped at
"99+") and in the panel's row in Settings. Accessibility: part of the tab's label.

## Gallery coverage

`PanelGallery.coverage` is THE list of component states, one key per state above (`root.badge`, `toolbar.*`,
`list.*`, `table.*`, `detail.*`, `form.*`, `grid.*`, `board.*`, `state.*`, `unknown.node`); `PanelGalleryTests` checks the pages
cover it exactly and that every node, toolbar, field and accessory kind and every role appears. A new component or
state adds a key, a page entry and its bullet here. Client-only states (hover, selection, focus, pressed, busy,
collapsed) aren't data: screenshot tests apply them to the gallery pages.
