# ADR 0088: what scrolls keeps its start, and a list asks for rows a few times

Status: accepted, 2026-12-23. Adds to ADR 0021 and ADR 0059. Evidence: `src/core/scroll_test.zig`.
Closes: nothing.

## Decision

1. In an element that scrolls, what does not fit goes out only at the end of each axis that scrolls, whatever
   `justify_content`, `align_content`, `align_items`, `justify_items` or `align_self` say. So do the lines that
   wrap, the cells of a grid and an absolute box without insets. With room left, `.end` and `.center` do what
   they always did. CSS calls it `safe`. An axis that does not scroll is as browsers place it.
2. A list may ask for another frame by itself 16 times in a row while its height stays the same. Then it waits
   until something happens, and the window tells it once, as it does for a list without a height: it stops the
   app in a debug build, and it is a warning in the others.
3. The rows of a list go in one column that does not wrap. Another style is refused where the list is opened, as
   another direction already was in a list with rows of any height.

## Why

- A chat uses `.end` to have its first messages at the bottom. With more than what fits, the first rows went
  above the box, where nobody can scroll. The list measured less than what it had, and described rows for ever.
- A picture that is centered in a box that scrolls on both axes lost what was above it or at its left. Until
  2026-12-24 this only looked at the main axis.
- A mistake in a style, such as rows that are one over another, used a whole processor with nothing moving, and
  nobody was told why.
- Lists whose rows are as tall as they say need two or three frames, and one that grows with its rows changes
  its height each time, so 16 is far from both.

## Consequences

- The engine that lays out has two more bits for each box, one for each axis. Boxes that do not scroll are as browsers place them.
- A list that has really many things to correct at once would show some rows late, after the next event.
