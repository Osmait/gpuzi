# ADR 0100: a view that reads the place of its list is described again when it is another

Status: accepted, 2026-12-24. Evidence: two tests in `src/runtime/measure_test.zig`.
Closes: nothing.

It adds to ADR 0072, which stays as it is.

## Decision

1. **`Context.row_place`** in `describe` also asks for more: the view is described again when another row is
   the first one that is seen, and when the end of the list comes or goes. A part of a row does not count.
2. It works for a list that is not here yet, or has no rows: the view is described again once it has a place.
3. A view may move the end of its list by saying something else there. After 8 times in a row without
   anybody scrolling, it is left alone.
4. `Context.scroll_of` stays as it was. It changes in each frame of a scroll, and a view that needs that asks
   with `next_frame`.

## Why

- A list describes more rows than are seen, so it can scroll without its view being described. A button that
  goes to the last message, or an index with the section that is read, was then late or wrong. The guide
  itself suggested that button.
- It is the same rule as for `window_state`, `color_scheme` and `focus`: who reads it hears when it changes.
- In GPUI every scroll draws the whole view again, or the app hears it with `ListState::set_scroll_handler`.

## Consequences

- A chat that reads its place is described once for each row that goes by.
- An app that calls `row_place` in a handler is described once more than before.
