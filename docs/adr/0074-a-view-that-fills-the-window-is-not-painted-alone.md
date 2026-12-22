# ADR 0074: a view that fills the window is not painted alone

Status: accepted, 2026-12-22. Evidence: `measure-dashboard`, both versions in turns, and the system `frame`
of the simulator.
Closes: nothing.

This narrows point 2 of ADR 0035.

## Decision

1. **A changed view with more than half of the shapes of the window is not tried alone.** The window is
   written once, to the scene that nobody sees.
2. **A view with 64 shapes or fewer is always tried alone.** In a small window nothing of this matters.

## Why

- To paint a view alone it is counted first and written after. With most of the window in it, that is more
  work than writing the window once.
- Worse, the views that hold a window often change in how many shapes they have, as when a light goes on in a
  menu. Then all of it was counted only to find out that it could not be painted alone.
- Median of the p50 of six runs of the app of S6, with 3,000 rows: the side bar went from 44 to 29 µs, the menu
  from 74 to 56 and a scroll from 45 to 31. A row under the mouse stayed in 15, and a letter in 63.

## Consequences

- The result is the same, shape by shape: it is the path of a frame that is painted whole.
- `Frame.painted` says `everything` in more frames than before.
- Drawing only a part of the window was studied at the same time. It takes time from the GPU and none from the
  CPU, which is where an answer is late, so it waits until the energy is measured.
