# ADR 0048: a grid is opened with its columns and rows, and follows the browsers

Status: accepted, 2026-12-21. Evidence: `test.layout.grid`, `simulation.layout.grid`, and the `frame` system
with its faults.
Closes: nothing.

## Decision

1. **`Builder.open_grid(element, template)` opens an element whose children go in columns and rows.** The
   template is copied, and a window has room for 64 of them, with up to 16 columns and 16 rows that say
   their size. The rows after those are all alike, up to 1,024.
2. **A column is a length, as wide as its content, or a share of what is left**: points, `auto` and `fr` of
   CSS. The other functions of CSS (`minmax`, `repeat`, `fit-content`, names, `dense`) are not here.
3. **Each child may say its first column, its first row and how many it takes**, in `Style.column` and
   `Style.row`. The others go in order after the one before.
4. **Where the browsers and the specification differ, the browsers win.** There are three places, each with
   a comment in `grid.zig` or `engine.zig`: an item that crosses a share while the width is asked for, the
   rows of a box without a height, and an absolute box without insets.
5. **The columns are worked out with the widths and the rows with the heights**, in the same two walks as
   flex (ADR 0011).

## Why

- `Element` has no room for one more pointer in the 6 MiB of a description, and most elements are not a
  grid. As something that is opened, like `open_rows`, it takes 4 bytes that were empty.
- Where an item is in its grid fits in the bits that the item had free, so a node still takes 384 bytes.
- Firefox and Chromium agreed with each other in almost every random tree, also where the text of the
  specification says something else. Whoever writes a grid has learnt it from them.

## Consequences

- An element with a text or a view cannot be a grid: they go inside of it.
- Baselines do not align items, as in flex.
- A grid of 1,000 items of which 143 take two columns is laid out again for another width in 0.27 ms.
- The engine takes 34 KiB more, whatever the window has, for the rows of the grid that it works on.
