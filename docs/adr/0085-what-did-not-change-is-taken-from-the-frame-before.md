# ADR 0085: what did not change is taken from the frame before

Status: accepted, 2026-12-23. Evidence: the systems `frame` and `hover` of the simulator, and the
instructions of each step in the app of S6.
Closes: nothing.

## Decision

1. **When the whole window is put together again, a view may be taken as it was,** with everything inside:
   its shapes, its hit areas and its stops are copied from the frame that is seen.
2. **Only if three things are true.** Nothing in it or inside of it changed. What is around it is the same: its
   corner, its clip, who answers a click for it, what scrolls it. And it starts in the same place of each list.
3. **Each view remembers when what is inside of it was really painted** (`Place.since`), so the places inside
   stay right without going through them.
4. **Nothing is taken from a frame where something floated,** because what floats is after everything else.

## Why

- The view that holds the window also holds the side bar or the menu. When the mouse goes from one item to
  another, that view changes, and ADR 0074 paints the window whole. More than half of the instructions of that
  step were painting tables and charts that nobody had touched.
- In the app of S6 with 3,000 rows, 27 lights in the side bar went from 11.3 to 6.8 million instructions of the
  whole program, in turns and three rounds. zui takes 5.3. Instructions hardly depend on how busy the computer
  is.
- On a quiet one the response did not change by more than the rounds differ. It is 0.16 to 0.21 ms with and
  without this, and much of it is not painting. What this saves is work of the processor.
- A changed view that is small is still painted alone. This is for the ones that are not.
- The third condition is stricter than it has to be: with one shape more before it, a view is painted again.
  To take it then, each place would count from the one around it, and the stops from each other. The usual
  change is one light that goes off and another that goes on, and that moves nothing after them.

## Consequences

- The result is the same, shape by shape. The simulator compares each frame with one made from nothing.
- `Frame.taken_count` says how many were taken in the last whole frame.
- A list that scrolls gains nothing: everything in it moved.
- Each view takes 256 B, and it took 192.
