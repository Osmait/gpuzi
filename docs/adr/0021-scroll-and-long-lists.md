# ADR 0021: scroll, and lists that only have the rows that are seen

Status: accepted, 2026-12-19. Evidence: the system `scroll` of the simulator, `src/core/scroll_test.zig` and
`zig build measure-text`.
Closes: nothing.

## Decision

1. **The frame keeps how far each thing has scrolled**, not the app. It is the only one that knows how tall
   things are and how much can be seen, and it keeps it with the node, so it follows the element when a list
   changes its order. An element that scrolls needs a key.
2. **A long list asks which rows to describe.** `builder.open_rows` takes how many there are and how tall one
   is, and gives the first one and the last one. All the rows of such a list are equally tall.
3. **The rows are known before the layout.** How tall the list will be is not known yet, but it is almost
   never more than the window or than it was. So there are rows for that height from the first one that may
   be seen. Some are described in vain, and there is no gap when the window grows. Only a list that is
   taller than the window, inside of something that scrolls, gets the rest of its rows one frame later.
4. **Rows come in groups of eight.** Scrolling inside of the group describes nothing: it only paints again.
5. **A wheel moves the closest thing under the pointer that can still move that way**, and if it is at its
   end, the one around it. Which thing is under the pointer comes from the frame that the user sees (A3).
   How far it is comes from the last position asked for, or fast turns of the wheel would be lost.
6. **Positions are in 64 bits and only differences reach the 32 bits of the scene.** With 100,000 rows of 24,
   the last one is at 2.4 million, where 32 bits only tell quarters of a unit.
7. **The content moves in whole pixels.** Letters stand on whole pixels, and otherwise they would shake
   against their boxes.
8. **Something can be asked to be seen**: a row of a list by its number, and whatever gets the focus with the
   keyboard. It moves as little as possible.
9. Only up and down. What is inside something that scrolls does not shrink to fit in it.

## Why not something else

- The offset in the state of the app: it would need the height of what is seen, which is only known after
  the layout, one frame too late. A list would show a gap each time that the window grows.
- Rows of any height: finding the row at some height needs the heights of all the rows before it. That is
  another kind of list, for when an app needs it.

## Consequences

- The offset is not in the state that an app saves and restores. A recording of the input gives it again.
- A list in a window of 1,080 with rows of 24 describes up to 64 rows when it is far from its end, and twice
  as many near it.
- Sideways there is nothing yet. A text field moves its own text.
- The thumb that shows where one is cannot be dragged.
