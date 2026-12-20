# ADR 0030: views that nobody sees

Status: accepted, 2026-12-19. Evidence: the system `frame` of the simulator and `zig build measure-dashboard`.
Closes: nothing.

## Decision

1. **Each view knows how far up and down it paints**, from its own corner: its boxes, its shadows and the
   lines of its texts. It is worked out when the view is painted again.
2. **A view that is all above or all below what can be seen is skipped whole** when the window is put
   together. If there is any doubt because of rounding, it is not skipped.
3. **Some views are never skipped:** those with another view inside, with something for the keyboard, with
   something that scrolls or clips, or with a caret or a selection. The keyboard also goes to what is not
   seen, and the rest would need its own rules.

## Why

gui-bench has a table of 3,000 orders where each one is a view. Opening a menu over it took 5 ms, because
each shape of each order was looked at twice to find out that it was not seen. The menu has nothing to do
with the orders, so it should not pay for them.

- Asking the app to say what is seen is what a list with `open_rows` does, and it is still the way for long
  lists. But an app with a table of some hundreds of rows should not have to think about it.
- The same could be done for each element and not only for views. It would help a view with thousands of
  elements, but then each one has to be followed by the last one inside it, also for the clicks.
- To the left and to the right nothing is skipped. What is long is long downwards.

## Consequences

- Rows that are views cost less than rows written inside one view. That was already true for a change in one
  row, and now it also is for a change around them.
- The one who reads the lines of a text to know how far it goes is the one that paints it again, so a view
  with much text takes a little longer when it changes.
