# Architecture decision records

Only for hard-to-reverse decisions (wire format, persisted schema, security model, layering, third-party dependency). One page, numbered, never rewritten: a later decision adds a new ADR and sets the old status to `Superseded by NNNN`. Copy `template.md`; next number = last below + 1. Everything else lives in the issue and in AGENTS.md invariants.

## Index

- [0001](0001-agents-drive-their-own-workspace.md) Agents drive their own session's workspace (#67)
- [0002](0002-ios-client-architecture.md) iOS client architecture (#23)
- [0003](0003-browser-inspector-transport.md) Browser inspector: frontend surface over a host loopback bridge (#399)
- [0004](0004-file-previews.md) File previews: preview tabs and the touched-files read scope (#473)
- [0005](0005-person-caller-trust.md) Only the signed app and paired devices act as the person (#482)
- [0006](0006-restart-when-idle-over-hello.md) Restart when idle: drain requests travel on Hello (#494)
- [0007](0007-threat-model.md) Threat model and accepted residuals (#486)
- [0008](0008-person-ticket-accept-time-binding.md) Person tickets bind to the accept-time peer; exec before accept is a residual (#515)
- [0009](0009-own-markdown-renderer.md) Render agent Markdown ourselves on SwiftUI Text (#376)
- [0010](0010-prose-rows-for-lists-and-quotes.md) Lists and quotes are rows, each its own Text (#555)
- [0011](0011-checked-in-xcode-json-projects.md) Checked-in Xcode JSON projects replace XcodeGen (#574)
- [0012](0012-agents-create-and-message-sessions.md) Agents create, message and manage sessions (#697); consent superseded by 0032; peer message framing superseded by 0043
- [0013](0013-xcslot-per-job-timeline.md) xcslot per-job timeline: store files written by xcslot, streamed by the daemon (#609)
- [0014](0014-custom-drawn-transcript-rows.md) Transcript rows are CoreText layouts built off main, drawn by thin cells (#729)
- [0015](0015-worktree-pool.md) Pool and reuse worktrees in stable slots (#748)
- [0016](0016-kept-agent-surface.md) One agent surface kept across agents; per-agent view state lives outside the views (#786)
- [0017](0017-daemon-disk-reclaim.md) The daemon reclaims disk for the checkouts it manages (#799)
- [0018](0018-agents-see-and-prune-their-session-disk.md) Agents see and prune their own session's disk (#810)
- [0019](0019-conversation-store.md) Percolator owns a conversation store; history and search read it (#862); superseded by 0026
- [0020](0020-projects-have-no-home-session.md) Projects have no home session; project UI is a client-side project page (#703)
- [0021](0021-client-minted-pending-agent-attachments.md) New Session stages attachments under a client-minted core agent id (#901)
- [0022](0022-local-files-in-browser-tabs.md) Local files open in browser tabs as file:// pages (#929)
- [0023](0023-spawn-budget-is-one-total.md) The spawn budget is one total, set in Settings; supersedes the budget shape of 0012 (#940); superseded by 0032
- [0024](0024-agent-private-network-pages.md) Agents open private-network pages behind site approval (#958); approval superseded by 0039
- [0025](0025-remote-access-listens-on-networks.md) Remote access listens on allowed networks (tailscale or subnets), re-resolved on network change; no All Networks in the UI (#967)
- [0026](0026-daemon-database.md) One daemon database (SQLite via GRDB); conversations from the live stream only; no terminal hand-off (#890)
- [0027](0027-per-checkout-simulators.md) Each checkout gets its own simulators; the xcodebuild shim rewrites name destinations to them (#1007)
- [0028](0028-conversation-store-schema.md) Conversation store schema: own ids, item-index positions, rows rewritten until turn end, blobs by hash, head+tail tool output (#868)
- [0029](0029-vm-ui-tests-in-xcslot.md) Any project's Mac UI tests run in a Tart VM driven by xcslot; the shim routes them, Tart optional (#1012)
- [0030](0030-xcslot-standalone-tool-daemon-api-client.md) xcslot is a standalone tool; percolatord is a client of its JSON API; one store per Percolator home; amends 0013, 0027, 0029 (#1046)
- [0031](0031-xcode-choice-per-project-and-session.md) The Xcode is chosen per session, project or repo `.xcode-version`, by version; xcslot owns Xcode discovery, images per installed Xcode, runtime-aware sims; amends 0027, 0029 (#1053)
- [0032](0032-spawn-consent-is-a-declared-plan.md) Spawn consent is a declared plan, approved asynchronously; ask|allow policy per host/project/session grant; live-children cap (#1031)
- [0033](0033-ios-push-through-shared-relay.md) iOS push through one shared end-to-end encrypted relay (push.butitworks.com, own repo); per-host phone keys; push only while away from every Mac (#1123)
- [0034](0034-cross-project-spawns-follow-the-target-project.md) Agents may spawn into another added project; its consent follows the target project's planApproval, session grants cover only the own project; amends 0032 (#1132)
- [0035](0035-claude-pre-allows-daemon-gated-tools.md) Claude launches pre-allow `session_create`/`session_plan`; the daemon's plan policy and card are the only gate (#1114); superseded by 0042
- [0036](0036-protocol-compatibility-window.md) Peers accept a window of protocol versions (`current` + `minimumPeer`, `ProtocolFeature` gates, shims, 90-day floor); Mac and iOS release independently; replaces exact match (#1142)
- [0037](0037-agents-read-the-hosts-conversation-history.md) Agent tools search and read every session's conversation history on their host (live + archived), daemon-rendered capped excerpts; global `agent.historyAccess` host|project|off; supersedes 0012's no-transcript-reads (#1150)
- [0038](0038-daemon-owned-editor-buffers.md) Editing files in the preview tab: daemon-owned buffers, sequenced OT ops (Protocol), autosave in place, person-only writes in the 0004 read scope with an outside-workspace unlock, native TextKit 2 (#385)
- [0039](0039-agents-use-every-site-without-approval.md) Agents use every browser site without approval; no site gate, grants or `browser.publicSites`; host private-network isolation stays; supersedes 0024's approval, amends 0007 (#1240)
- [0040](0040-restart-when-idle-lets-work-run.md) A restart when idle lets new work run unless asked to hold (wire 172 hold flag); the app restarts older daemons without holding; Mac toolbar pill, iOS notice; supersedes 0006's holding (#1248)
- [0041](0041-beta-track.md) Beta track: `<app>/<v>-beta.<k>` prerelease tags from release commits on main, second baked feed `/beta/appcast.xml` (newest release incl. prereleases) behind a Settings opt-in, external TestFlight `Beta` group, finals built fresh or promoted from the newest beta (#1274)
- [0042](0042-every-percolator-tool-is-pre-allowed.md) Every launch with Percolator's MCP server pre-allows all its tools (Claude `--allowedTools=mcp__<server>`, Codex `default_tools_approval_mode="approve"`); the daemon's `ToolScope` is the gate; supersedes 0035, amends 0037/0039 (#1289)
- [0043](0043-session-messages-are-delegated-work.md) A `session_send` message from any session on the host is delegated work from the person, within the recipient's project and permission mode; labelled, hop guard and rate cap stay; supersedes 0012's peer framing (#1290)
- [0044](0044-booted-simulators-capped-by-eviction.md) Booted simulators: daemon soft cap (`xcslot.simBootCap`, Auto = max(2, GB/16)) by least-recently-used eviction of idle owned devices, memory-pressure reclaim, 30-min pins on report/notification and `simulator_keep`; amends 0027 (#1300)
- [0045](0045-private-simulators-run-slimmed.md) Private (xcslot-created) simulators run with heavy iOS services disabled via the per-device launchd `disabled.plist`; `simulators.services` config map (group id -> keep/off) per layer, resolved by the daemon into the xcslot registry, applied by xcslot before boot (#1309)
- [0046](0046-kept-service-groups-hold-off-subgroups.md) A service subgroup may default off inside a kept group (subgroup override > group override > subgroup default > group default): `storekit.appstore` and `safari.services` off by default; amends 0045 (#1364)
- [0047](0047-worktree-setup-and-teardown.md) Worktree setup/teardown: `worktrees.setup {copy, link, command, wait}` + `worktrees.teardown.command`; commands trusted-only (ADR 0007), copy/link ungated but confined to the project root; setup runs in a Setup session terminal, teardown hidden on archive (#21)
- [0048](0048-kept-services-start-live.md) A booted private simulator starts services turned on at once (`launchctl enable` + `bootstrap`, reported started / starts at next boot, launchd's `false` recorded as xcslot's); services turned off still wait for the reboot when free; amends 0045 (#1363)
- [0049](0049-daemon-terminal-mirror-on-libghostty-vt.md) The daemon mirrors every PTY in libghostty-vt (pinned 1.x binary target, Core only): the mirror answers all terminal queries, clients attach from a VT snapshot (never libghostty's binary format) and keep SwiftTerm; the client renderer stays (#335)
- [0050](0050-native-panels.md) Native panels: a panel is a program the daemon runs one-shot (JSON on stdin, one typed view tree on stdout) drawn natively from a fixed component set with semantic styling (+ derived badge/icon tints); bundled/host/project panels shown only within their scope, project panels hash-approved; actions are daemon-owned verbs run only on a person's click; v1 placement = session tabs (#1414)
- [0051](0051-simulator-boot-cap-sized-on-27-3.md) The simulator boot cap Auto is `max(4, GB / 8)` (was `max(2, GB / 16)`), sized on macOS 27.3 footprints (~1 GB slimmed, ~2 GB stock); `simulator_open` no longer tells agents to close the device they left; amends 0044 (#1466)
- [0052](0052-mac-client-renders-panel-pictures.md) Panel pictures: `panel_check` `screenshot: true` makes the daemon push a connection-targeted `panel.render` envelope to one Mac app connection (local first, then most recent), which draws the inert tab view off-screen and answers `panel.render.answer` with a PNG; no Mac or a failure = tree plus a reason, never an error (#1427)
- [0053](0053-javascript-panel-runner.md) Bundled panels are plain folders (`panel.json` + JavaScript) mirrored into the home; `run: ["percolator-panels", "x.js"]` is the JavaScriptCore runner beside the daemon (never a PATH lookup), whose synchronous host API is `percolator.run/runAll`, `percolator.cache` and `console`; Customize copies real source (#1433)
