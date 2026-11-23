# Simulator picture (UI side) internals

How `PercolatorUI/Simulator/` draws a foldable. Read on demand; rules for every change: `packages/PercolatorUI/AGENTS.md` Simulator. Update in the same change that alters the behavior.

## Fold (#292)

- Drawn screen: at a pose end (hinge within `poseTolerance` of 0/180) the hinge decides ahead of the worker, in between the lit screen (`SimulatorFold.target`; never draw ahead of a swap SpringBoard may not do: pending would never end). Resting bend <= `maxRestingBend` (stylised, never the true angle).
- `SimulatorFoldDriver` runs `plan` (close: swing to 180 then cover; open: inner at 180 then swing). Lit != drawn = `pending` (dim + blur, input gated; drawn turn/aspect stand-ins in `drawnState`).
- Inner screen drawn TWICE, both always present while inner (a bend must ease from where it is): stationary half carries the picture + the one `simulator-frame` element; moving half = `mirror`, accessibility-hidden.
  - Ring: `SimulatorPictureMirror` shares the IOSurface.
  - Lane: `LaneDecoder.mirrorLayer`, on from the first `SimulatorVideoMirrorView` for the decoder's life (no keyframe request: re-enabling would blank it up to 10 s), starts at a keyframe, a failed main frame stops it until the next.
- Both halves tilt toward the viewer, half the bend each, unshaded (`bends`, Device Hub); closing, the stationary share flattens while the moving half swings to 180 (black back past 90). Moving half = the one DRAWN left (or top) from the group's turn (`Geometry(_:degrees:)`), like a book.
- Area drag/pinch never take a gesture starting over the screen (`SimulatorZoom.areaGestureApplies`). Focus ring at the zoomed `screenRect` (clipped by the area), touch layer at the visible part. A lit-screen swap's turn snaps (`SimulatorPoseChange.turnDuration`).

## Zoom (#292)

- `SimulatorZoom`, applied outside the group. Zoom keys only while the picture has focus (⌘1-9 = session switch). Nothing in the surface wider than the pane (a fixed-size child widens the surface ZStack and pushes the bars out).

## RingRenderer (`Simulator/RingRenderer`)

- Copies each frame into 4 reused IOSurfaces (the surface picks its own stride, copy row by row).
- Adaptive timer, not a free-running 60 Hz one (it beats against the writer).
- Paused while hidden (#651): `SimulatorRingView.pauseWhileHidden` stops the renderer when its `RotatedLayerHostView` leaves its window or the window's `occlusionState` loses `.visible` (minimised, other Space, fully covered), `start()` on shown again (reopens the ring, last frame kept). Only changes are reported (`reportedShown`).
- Throughput run (alone): `PERCOLATOR_PERF=1 scripts/test.sh PercolatorUI --filter RingRendererThroughput 2>&1 | grep 'fps ring'`.

## Screenshot toast (#312, #392, #393)
- `savePNG` = `fullPNG` only when `useFull` and loaded, else the inline `png` (the thumbnail is always the inline one); `show(png:full:)` resets the full-res state. Rules pure in `SimulatorToastFullResolution`.
