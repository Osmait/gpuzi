# ADR 0088: what scrolls keeps its start, and a list asks for rows a few times

Status: accepted, 2026-12-23. Adds to ADR 0021 and ADR 0059. Evidence: `src/core/scroll_test.zig`.
Closes: nothing.

## Decision

1. In an element that scrolls along its main axis, what does not fit goes out only at the end, whatever
   `justify_content` says. With room left, `.end` and `.center` do what they always did. CSS calls it `safe`.
2. A list may ask for another frame by itself 16 times in a row while its height stays the same. Then it waits
   until something happens, and the window tells it once, as it does for a list without a height: it stops the
   app in a debug build, and it is a warning in the others.
3. The rows of a list go in one column that does not wrap. Another style is refused where the list is opened, as
   another direction already was in a list with rows of any height.

## Why

- A chat uses `.end` to have its first messages at the bottom. With more than what fits, the first rows went
  above the box, where nobody can scroll. The list measured less than what it had, and described rows for ever.
- A mistake in a style, such as rows that are one over another, used a whole processor with nothing moving, and
  nobody was told why.
- Lists whose rows are as tall as they say need two or three frames, and one that grows with its rows changes
  its height each time, so 16 is far from both.

## Consequences

- The engine that lays out has one more bit for each box. Boxes that do not scroll are as browsers place them.
- A list that has really many things to correct at once would show some rows late, after the next event.
