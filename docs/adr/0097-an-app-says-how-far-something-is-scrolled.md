# ADR 0097: an app says how far something is scrolled

Status: accepted, 2026-12-24. Evidence: the event `go` of the system `scroll` of the simulator, with the fault
`goes_to_a_place_only_down`, and a test in `src/core/scroll_test.zig`.
Closes: nothing.

## Decision

1. **`context.scroll_to(key, offset)` moves what scrolls to a place,** across and down from its start, in the
   same units as `scroll_of`. It waits for the element if it is not there yet, as `reveal_row` does.
2. **A place past the end is the end.** The next frame says where that is, because the same turn may have made
   the content larger.
3. **A list with rows of any height stays where it is.** Nobody knows how far its rows are from the first one
   (ADR 0059), so it only hears `reveal_row`.
4. **It shares the eight wishes of `reveal_row`,** and the last wish for each element counts.

## Why

A canvas that is dragged with the pointer has to follow it, and one that is made larger keeps the same thing in
its center. Both are the same area that the wheel moves, so its place cannot be kept by the app alone. The port
of a real app needed both for the map of a workflow. GPUI has `ScrollHandle::set_offset` for the same.

## Consequences

- There is no movement in between: it is there in the next frame. An app that wants to slide there asks for
  one place in each frame, with `next_frame`.
