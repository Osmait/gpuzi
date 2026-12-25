# ADR 0136: what is modal

Status: accepted, 2026-12-25. Evidence: `src/runtime/dialog_test.zig`, `examples/guide/dialog.zig`, and the system
`focus` of the simulator with the faults `tab_leaves_what_is_modal`, `focus_lost_after_what_was_modal` and
`press_behind_what_is_modal`.

Closes: nothing.

## Decision

1. **`Keys.is_modal`** says that only the element and what is inside of it take input while it is there: the
   pointer, the wheel, the keys and the shortcuts. Of several, the one that is painted last counts.
2. **Each frame says it for itself**, with the list of elements that hear keys. So what a person sees and what
   answers are always of the same frame.
3. **The focus goes in, and goes back to where it was**, up to four deep. If the app asks for another place, that
   one counts.
4. **Shortcuts do not go out of it**, not even those of the whole app. A question about what is not saved must not
   be passed by with ctrl+q.
5. **Whoever does not see the window finds only what is inside.** AT-SPI and VoiceOver hear that it is modal.
6. **`Dialog`** of the controls is made with it: a shade over the window, a title, a view of the app, and
   `on_close`, which escape tells, and a click out of it if the app wants. The app decides whether it closes.

## Why

- A second window is slower, is placed by the desktop, and cannot be over one view.
- In the controls alone it would be a shade that takes the clicks. Tab, the wheel, the shortcuts and the screen
  reader would go through it.
- It is not a float. A float is a popup, which the desktop places, and there are only four.
- It is a field of `Keys` and not of `Element`, so what does not use it pays nothing.

## Consequences

- A title bar that the app paints is behind too, so it does not move the window while a dialog is open.
- An app that has to be able to quit answers that action inside of the dialog. The button of the desktop that
  closes the window works as always.
- An `alert` or a `status` that is behind is not said while the dialog is open.
