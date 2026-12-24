# ADR 0098: an element may know that the pointer is inside it

Status: accepted, 2026-12-24. Evidence: the system `hover` of the simulator and the test of `Keys.on_inside`.
Closes: nothing.

It adds to ADR 0043, which stays as it is.

## Decision

1. **`Keys.on_inside` hears that the pointer came inside an element, and that it left**, with a `Hovered`,
   as `on_hover` does.
2. **Every element around the pointer that asks is told**, up to `insides_max` (8), the closest ones. First
   who it left, from the inside out, and then where it came, from the outside in.
3. **A press changes nothing.**

## Why

- A row that shows its buttons only under the pointer could not be made with `on_hover`. A button with a
  tooltip hears it too, so the row was told that the pointer had gone, and took the button away from under
  it. And a press counts as going away, so the button was gone before it was let go, and never ran.
- To change `on_hover` would bring back what ADR 0043 avoids: the tooltip of a row and the one of its button
  at the same time, and a tooltip over a menu that was just opened.
- GPUI has the same two things: `on_hover` and the hover of a group.

## Consequences

- `on_hover` is for a tooltip and a submenu. `on_inside` is for what is there only while the pointer is.
- Beyond eight elements that ask around one point, the ones farther out are not told.
