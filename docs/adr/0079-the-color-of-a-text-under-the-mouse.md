# ADR 0079: the color of a text under the mouse

Status: accepted, 2026-12-22. Evidence: the check `icons_take_the_color_around` of the system `hover` of the
simulator, with two faults, and `src/core/texts_test.zig`.
Closes: nothing.

## Decision

1. **`Paint.hovered_color` is the color of the text and the image of an element while the mouse is over it.**
   Transparent, which is the default, means that nothing changes. As with `hovered_fill`, nothing is described
   again (ADR 0029).
2. **What is inside takes it too, in the same view,** so a button says it once for its icon and its label. The
   closest one that says a color and has the mouse over it counts.
3. **What has a color of its own keeps it:** a part of a text, and an image without a `tint`. A photo in a row
   does not turn blue. An image that says a `hovered_color` is an icon, also when it is white and has no tint.
4. **It is in `Paint` and not in `Element`.** In the element, it would take 8 bytes more from each one, and the
   budget of what is described in a frame has no room. Few elements say it.

## Why

A quiet text that lights up needed `on_hover`, a state and a new description, twice for each row that the mouse
crosses. The port of a real app found it: its side bar did that only to change a color.

Something that is there only under the mouse, such as the buttons of a row, still needs `on_hover`. It changes
what can be clicked and what a screen reader finds, so the app has to know.

## Consequences

- A view shown inside does not take the color of what is around it, as with `opacity` (ADR 0039).
- The shadow of a look lost its optional, which was four bytes that said the same as its color. That is where
  the new flag of a node went.
