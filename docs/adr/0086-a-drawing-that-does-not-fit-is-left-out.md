# ADR 0086: a drawing that does not fit is left out

Status: accepted, 2026-12-23. Evidence: the check of drawings that do not fit in the scene of a screen, and
the two of the loop.
Closes: nothing.

## Decision

1. **An image or a drawing that becomes more shapes than its window has room for is left out of the frame.**
   Everything else is shown.
2. **What comes after it keeps its place.** Before painting one, a place is kept for each shape that is still
   to come, so letters and boxes always fit.
3. **The app is told once,** through `on_refusal`, with the pool `primitives`. It is told again only after a
   frame in which everything fitted.
4. **A view of the low interface that returns `error.SceneFull` does not end the app.** What it added is shown,
   and there is a warning in the log.

## Why

- A drawing is cut in strips of pixels, so it becomes more shapes on a screen with twice the scale. The limits
  are checked when the frame is described, and there the scale is not known yet. An app that was right on one
  screen ended when its window was moved to another.
- Keeping the frame before, as for the other limits, does not always work here: the first frame has none
  before it, and after a change of scale the old one has another size.

## Consequences

- An app sees that something is missing, and not that it stopped.
- In a debug build the refusal of `on_refusal` by default still ends the app, as for any other limit. Whoever
  wants to go on gives their own.
- The type of `View.draw` stays the same.
