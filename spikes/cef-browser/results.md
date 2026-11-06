# CEF browser spike results (#315)

Date: 2026-11-06. Machine: Apple M5 Pro, macOS 27, one display. CEF 156.0.14 (Chromium 156.0.8078.48), arm64 minimal distribution.

Thresholds are the ones written in the plan; the person did not object to them but did not explicitly confirm them either.

## Criteria

| # | Criterion | Result | Evidence |
|---|---|---|---|
| 1 | `CALayerHost` shows another process's `CAContext` (no CEF) | Pass. Coloured layer upright, confirmed by the person on screen | `layerprobe/probe.m` |
| 2 | Embed on screen: upright, correct scale | Pass. Page upright at 1 CSS px = 1 point; identity `CALayerHost` in a geometry-flipped container, no scale fix needed; Chromium's own layer has an identity transform and a 0x0 frame, the host-reported `scale` is meaningless (use `backing`, 2 here). Confirmed by the person | viewer.log layer dump |
| 3 | Resize behaviour and latency | Pass. 800x600, 1200x800, 600x400 reflowed cleanly (person); page size equalled window size after 23, 12 and 24 ms (includes one eval round trip, an upper bound); dpr 2 | viewer.log |
| 4 | Input: trusted, latency, momentum, text, IME | Pass. All pointer, key, wheel, composition-start/update events `isTrusted`; click to `pointerdown` 0.5-2.3 ms, key to `keydown` mean 0.65 ms (max 0.86 ms in the final run, 7.65 ms worst across all runs); text `hieé漢字` including IME composition; scroll momentum continued 355 ms after the gesture end (240 to 443); pinch 1.0 to 1.08. Exceptions: `compositionend` reports `isTrusted: false` (not compared with stock Chrome); real dead keys (⌥e) not verified end to end | out/input.json |
| 5 | Feel check (person) | Pass, not itemised: "everything seems to work, no crashing" with a mouse (first pass found a crash on pressing ⌘, since fixed). Trackpad momentum, rubber-band, real pinch, two-finger back, hover, `<select>`, context menu, emoji picker not individually reported | person |
| 6 | Locked screen frame rate | Pass. 60 ticks, all locked, 60.0 frames/s average (min 54.5, max 66.7), 0 stale. Measured with App Nap disabled by the host (see caveats) | lock-locked.log |
| 7 | Display asleep / no display | Partial. 62 ticks, 60.0 frames/s (min 54.5, max 64.4), 0 stale, but this Mac also locks on display sleep (all ticks `locked=true`), so "asleep but unlocked" was not isolated. A Mac with no display: not tested | lock-asleep.log |
| 8 | Host survives viewer quit, reattach | Pass. Host kept running; typed text, scroll position and frame counter intact after reattach (person) | person |
| 9 | Screencast to H.264: fps, CPU, latency, decode | Pass at 1464x1025: 55.9 fps delivered (60 captured), host CPU 73% of one core, frame-to-pixel-buffer p50/p99 0.53/5.1 ms, 3.8 Mbit/s, 1742/1742 frames decoded, 0 errors. 2000x1400: 55.8 fps, host CPU 132% (exceeds one core; JPEG over CDP is the cost, ~19% of the main thread parsing 290 KB frames, ~31% in the decode queue). Still page: one frame, 0.3% CPU. Loss recovery: long-term-reference refresh 43.6 dB with no dip; keyframe dips to 36.7 dB; no recovery 6 dB. Latency excludes Chromium's own JPEG encode and IPC | out/cast.json |
| 10 | Signing: ad hoc, Developer ID, notarization | Pass. Inside-out hardened signing, no `--deep`; renderer allow-jit, GPU allow-unsigned-executable-memory, plugin both plus disable-library-validation; renders under ad hoc and Developer ID; notarization Accepted, stapled, `spctl` accepted (`source=Notarized Developer ID`). Chromium still logs `process_requirement.cc` signature-validation error -67030 in every run (harmless; retest under a real LaunchAgent) | task-7-report.md |
| 11 | Bundle size | Host bundle 330 MB (CEF framework 326 MB, helpers 872 KB each); zipped 147,488,805 bytes (~141 MiB); extracted CEF distribution cache 380 MB | out/size.json |
| 12 | Fingerprint, LinkedIn, Google | Stock CEF: Chrome 156 on macOS, `webdriver` false, `window.chrome` present, 5 plugins, ANGLE Metal Apple M5 Pro, `Notification` undefined (detectable difference from real Chrome). LinkedIn: signed in through the viewer with no challenge; headless probe of `/feed/` stayed on the feed (title "Feed \| LinkedIn", no login redirect, no challenge), identical after a host restart (login persisted). Google: email entry reached the password/passkey page, no "browser not secure" block at that step; full sign-in not tested | out/fingerprint.json, out/probe-*.json |

## Permission prompts and notices found (each product-relevant)

- **Notification permission prompt** from the host on first launch: Chromium builds its banner-notification service on a background thread regardless of `--disable-notifications`, which asks the system notification centre for its default instance. Fixed by replacing that class method to return nil before NSApp and CEF start; evidence: the notification daemon's log no longer shows a connection from the host. A future Chromium that moves to the newer API would bypass it.
- **"Find devices on local networks" prompt:** Chromium's built-in DNS client sent UDP to the LAN resolver, attributed to the viewer as responsible process. Fixed with `--disable-features=AsyncDns,MediaRouter,DialMediaRouteProvider,CastMediaRouteProvider,OptimizationHints`, `--disable-background-networking`, `--disable-component-update`; evidence: Chromium's net log shows no LAN or multicast destination after the fix (11 connects before).
- **"App Running in Background" notice:** appears when a host the viewer started outlives the viewer. Avoided by starting the host from the shell and letting the viewer attach. A daemon-spawned background-only host should not trigger it; only the LaunchAgent's one-time "Background Items Added" notice is expected. Not verified with a real LaunchAgent.
- **Native JavaScript alert** shown by the host (caused by a spike test); fixed by answering all JS dialogs in the host.
- **Host activation:** the host became the frontmost app for ~2 s at launch. Fixed by `LSBackgroundOnly` plus the Prohibited activation policy and windows that can never become key or main; measured with a 50 ms poll of the frontmost app (never frontmost in 4 runs).

## Caveats on the evidence

- The 60 fps locked and asleep results were measured with an App Nap activity held by the host (enabled by the counter-logging option). Normal runs do not hold it; the product must hold it for every live browser.
- Steps judged on screen (embed, resize, feel check, reattach, sign-in) rest on the person's word; screen capture from the agent environment is not permitted, so there are no screenshots.
- Not verified: Mac without a display; asleep-but-unlocked; real dead keys; `compositionend` trust against stock Chrome; full Google sign-in; trackpad behaviour per item; the `-67030` error under a real LaunchAgent.

## Product notes (hazards and requirements for the real host)

- Authenticate every socket connection (peer token plus code signature), allow one owner and never silently replace a client; single-instance lock; delete the socket only if it is still ours.
- Turn the renderer sandbox on; the spike runs with the sandbox disabled.
- CDP policy: no `file:` navigation for agents, block `Input.dispatchDragEvent` files and the key-event `commands` field, limit and audit `Runtime.evaluate`, apply the same policy to raw navigate/eval messages; the spike allowlist is still bypassable (file reads through navigate plus evaluate, clipboard through a paste command).
- Implement context-menu, JS-dialog (done), file-chooser, print and permission handlers so no native UI ever opens from the host; `<select>` menus and popup windows need a path through the viewer (unverified that they would otherwise block the main thread).
- Hold an App Nap-off activity for every live browser; flush cookies on quit; add a SIGKILL fallback and confirm helpers exit when the host dies.
- Request integral points and even pixel sizes (a 1463x1025 frame encoded at 1462x1024); move the encoder warm-up (0.4-0.6 s) off the main thread with a watchdog; CEF parses every DevTools message on the main thread, so several casting tabs contend; capture the compositor surface (#330) to skip the JPEG round trip at large sizes.
- Send viewer key events as plain key descriptions, not raw event bytes, in both directions, checked against an allowlist.
- Hidden tab window: keep alpha 0 and mouse-ignoring; add `sharingType = none`, exclude from the Windows menu and accessibility, place behind the pane only while a local viewer is attached, otherwise off all displays (test that Chromium keeps rendering off-screen).
- Keep the notification-centre replacement and the network-disabling switches under a launch-time smoke check ("no permission prompts, no LAN traffic"); the host still contacts update and Google endpoints at startup (internet, not local network) and the product will want that off; no CRLSets or Safe Browsing with the background-networking switches.
- Packaging: sign nested code inside-out (Sparkle's pieces, then the CEF helpers and framework, then the app), never `--deep`; helpers live in `Contents/Frameworks` of the app with the `<app> Helper (X)` names; keep library validation on except for the plugin helper; staple after notarizing; add camera and microphone usage strings or deny media requests.
- `Notification` is undefined in the page, a bot-detection tell; stock CEF has no stealth.

## Decision

**Go.** Criteria 1, 2, 4, 6 and 9 meet the thresholds (9 at phone size; 2000x1400 exceeds one core), and criterion 10 passes beyond ad hoc (Developer ID signed and notarized). The local-native `CALayerHost` decision stands: it works on screen, with the screen locked, with a correct scale and fast native input. Next: #322 (host helper), starting from the product notes above.

Open follow-ups from this spike (candidate issues): peer authentication and CDP policy for the host socket; renderer sandbox; native-UI handlers (`<select>`, file chooser, print, permissions) routed through the viewer; password-manager and extension support in the browser; stock-Chrome comparison for `compositionend` trust and dead keys.
