# 0072. Chromium hands the host each page's frames as surfaces

- Status: Accepted
- Issue: #325

## Context

Chromium's GPU process draws pages into a layer context of its own. The host only knew that context's id, which was enough for the Mac app to show the page, but gave the host no pixels. Remote viewers were served from the DevTools screencast: Chromium read each frame back, compressed it as JPEG or PNG and sent it as text, and the host unpacked it. Full colour at 2560x1600 took 3.5 cores and reached 49 frames a second.

When the layer API is missing, Chromium instead passes the browser process one IOSurface per frame, uncompressed and in full colour. CEF 158 has no switch to ask for this, and the GPU process decides once, for every page.

## Decision

The helper that becomes the GPU process, which is our executable, makes the layer API look absent before Chromium asks. Chromium then sets each frame's IOSurface on a layer in the tab's own window. The host wraps the two QuartzCore methods that do this, shows the same surface in a layer context of its own that the Mac app hosts, and copies it at most 60 times a second for remote viewers' encoders. The DevTools screencast is gone.

Rejected: Chromium's tab capture (4:2:0 only, and needs a page allowed to capture); off-screen rendering (as fast, but without a native window typing, menus, drag and drop and accessibility would be ours to rebuild); ScreenCaptureKit (leaves Chromium's layers out, lights the recording indicator); keeping the screencast as a fallback (two paths to test for a pinned Chromium).

## Consequences

- Full colour at 2560x1600 and 60 frames a second takes about half a core, encoding included.
- Every frame, also for a viewer on the same Mac, now passes the host's main thread. A busy main thread delays frames there, so the rule never to block it also protects how smooth pages feel.
- Chromium draws into a surface again about two frames later whoever still holds it: it is read at once, on the main thread, or not at all.
- Each page view gets a context of its own, as Chromium's did: the new id tells the Mac app to drop input queued for the old page and send the focus again.
- This rests on private behaviour of the pinned Chromium. A CEF update that drops it leaves pages blank, and the real-host drive test fails.
