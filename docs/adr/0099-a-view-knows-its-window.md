# ADR 0099: a view knows the size of its window, and whether it is the active one

Status: accepted, 2026-12-24. Evidence: the test of `window_state` in `src/runtime/ui_test.zig`.
Closes: nothing.

It adds to ADR 0046, which stays as it is.

## Decision

1. **`WindowState.size`** is what the window measures, in units of the app.
2. **`WindowState.is_active`** says whether the person writes in it.
3. Both come from `Ui`, which knows them already: a platform leaves them out, and they are not recorded.
   A view that reads `Context.window_state` is described again when one of them changes, as before.

## Why

- An app that notifies the desktop has to know if the person is looking at it already.
- A view that is inside of another one could only know the size of the window if somebody passed it down.
  `Context.size_of` gives the size of an element of the view itself.
- GPUI has both: `Window::viewport_size` and `Window::is_window_active`.

## Consequences

- A view that reads the state is described at each step while the window is resized. All of the window is
  laid out again then, so this is a small part of it.
