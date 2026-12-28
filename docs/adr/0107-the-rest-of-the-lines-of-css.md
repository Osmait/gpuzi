# ADR 0107: the rest of the lines of CSS

Status: accepted, 2026-12-24. Evidence: 910 cases of Taffy in `tests/taffy`, where Chrome and Firefox laid out
the same boxes; the checks `reversed_order` and `aspect_kept` of the simulator, with a fault for each one.
Closes: nothing.

ADR 0151 changes point 3: what is inside may need more than the shape.

## Decision

1. **`Style.reverse` and `Style.wrap_reverse`** are `row-reverse`, `column-reverse` and `wrap-reverse`. The
   lines are worked out as always, and only the last step, which places them, is a mirror. `start` is then the
   other side, as `flex-start` in CSS.
2. **What scrolls keeps all of its content in reach.** There the mirror is of the content and not of the box,
   so nothing goes out by the start, where nobody could scroll to.
3. **`Style.aspect` is a number, and zero is none.** A height that is `auto` follows the width. A width that is
   `auto` follows a height in points, and that is settled before any layout. Stretching wins, as in CSS.
4. **`Align.baseline`** asks each item where its first letters stand. It goes down by the item at the top of
   each box, one after the other, so it needs no recursion. Whoever was asked says when that may have moved.
5. **`Style.row_gap`** is the gap between lines, and null is the same as `gap`.
6. **A style takes 112 bytes in the tree, from 104, and a box still fits in its 384.** `aspect` goes where a
   length that is `auto` leaves its number free, an item of a line reads its factors in the style, and what a
   look only says with a yes or a no shares one byte.
7. **What is described waits with its style packed.** An element of 368 bytes takes 312 there.
8. **The width that an absolute box takes from its height is given at the end**, when the height of its parent
   is known. It stays until something changes it, so it is not worked out twice.

## Why

GPUI has all five, because its engine is Taffy. A chat that starts at the bottom, a photo that keeps its shape
and a price beside its unit could only be done with numbers worked out by hand.

The budget of phase 2 is 6 MiB for the boxes and 6 MiB for what is described. Both were full. The two changes
of points 6 and 7 pay for the new fields, so no limit had to move.

## Consequences

- 170 cases of Taffy that were left out are run now. What is still left out is in `tests/taffy/left_out.zon`,
  with its reason: a side of the page inside something reversed, percentages in the margins, sizes by keyword.
- `baseline` in a grid is `start`. In a column it is too, as in CSS.
- A fixed `Style` has 29 fields. Whoever adds one has to find its place in `packed_style.zig`.
