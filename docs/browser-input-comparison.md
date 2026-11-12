# Browser input: host vs stock Chromium (#345)

Procedure and result record. Probe page: `helpers/browser-host/tests/manual/input-probe.html`.

## Setup

```bash
python3 helpers/browser-host/tests/manual/probe_server.py 8791
```

- Stock Chrome: `http://127.0.0.1:8791/input-probe.html?c=helium` (any Chromium-based browser close to stock; baseline was Helium; add `&tall` for the page-level scroll cases).
- Host: Percolator Dev, browser tab on `http://127.0.0.1:8791/input-probe.html?c=host`.
- Every event is posted to the server and appended to `helpers/browser-host/tests/manual/logs/<c>.log` (git-ignored); the agent reads these files. Click "Clear" in the page between cases (it only clears the view) and say the case number when done.

## Cases

1. Dead key, US International or ABC with Option-E: `Option-E` then `e` -> expect `é`. Also `Option-E` then `x` (non-combining -> `´x`), `Option-E` then Space (-> `´`), `Option-E` then Escape (cancels).
2. Dead key in input, textarea, contenteditable (same sequence as 1).
3. Press-and-Hold accent popup: hold `e`, pick `é`.
4. Japanese IME (Hiragana): type `nihongo`, Space to convert, Return to commit; then repeat and Escape mid-composition; Backspace mid-composition.
5. Emoji picker: Ctrl-Cmd-Space, pick one; also Fn-E.
6. `compositionend`: record `trusted=` in both browsers (host `false` in the spike; does Chrome report `true`?).
7. Trackpad: at the scroll zone ends rubber-band; two-finger horizontal swipe back/forward (navigate to a second URL first); real pinch (look for `wheel ctrl=true`); hover over the tooltip box ~1.5s (tooltip visible?).

## Results

Baseline Helium (Chromium-based), host = Percolator local view, same Mac and input devices.

| Case | Same? | Notes |
|---|---|---|
| 1, 2 Dead keys (Option-E then e / x / Space) in input, textarea, contenteditable | yes | Same event sequence: `Dead`/keyCode 229, `compositionstart/update/end`, `insertCompositionText`; `é`, `´x`, `´`. |
| 3 Press-and-Hold, 4 Japanese IME, 5 emoji picker by paste | yes | No difference reported. |
| 5 Ctrl-Cmd-Space emoji picker | no | Page got a plain Space keydown; chord not handed to the system. Filed #372. |
| 6 `compositionend` trust | yes | `trusted=false` in both: stock Chromium behaviour, not a host bug. |
| Modifier-only keys (Alt, Meta) | no, fixed | Helium logs keydown/keyup, host none (`flagsChanged` dropped). Fixed in #373 (wire 92): modifier codes 0x36-0x3E as `key` -> host `flagsChanged:`, `drive_host.py` check "modifier keys alone". |
| 7 Rubber-band (page scroll, fling into the end) | no, fixed | Synthesized scroll CGEvents had timestamp 0: no velocity, no fling bounce. Fixed in #345, `drive_host.py` check "fling past the page end bounces" (gutter 0 before, 25-57 px after); confirmed on a trackpad. |
| 7 Pinch | no, fixed | No magnify input existed. Added `magnify` (wire 73, Protocol/mac/host); anchored at the pointer after fixing the event window (#345, `drive_host.py` checks "pinch at 70%/10% of the width ..."); confirmed on a trackpad. |
| 7 Two-finger back/forward swipe | no, fixed | Did not navigate in the host (Alloy tabs: Chromium's HistorySwiper needs a Chrome `Browser`). Host-side swipe from the renderer's overscroll (#374, `swipe_nav.h`), `drive_host.py` `PBH_SWIPE=1`; local view only (remote wheels arrive as phase-less CDP input); no arrow overlay (stock shows one). Mouse back/forward (buttons 3/4, or navigation swipe events as SteerMouse posts) step history in both views. |
| 7 Hover tooltip | not verified | Needs a person looking at the page. |

Notes: inner `overflow:auto` boxes do not rubber-band in stock Chromium (only the page); compare with `&tall`.
