# ADR 0085: what did not change is taken from the frame before

Status: accepted, 2026-12-23. Evidence: the systems `frame` and `hover` of the simulator, and the
instructions of each step in the app of S6.
Closes: nothing.

## Decision

1. **When the whole window is put together again, a view may be taken as it was,** with everything inside:
   its shapes, its hit areas and its stops are copied from the frame that is seen.
2. **Only if three things are true.** Nothing in it or inside of it changed. What is around it is the same: its
   corner, its clip, who answers a click for it, what scrolls it. And it starts in the same place of the lists
   of hit areas and of stops. (Not since ADR 0153: only the shapes and areas move, and an area says who it is of.)
3. **Its shapes may start in another place of their list.** Each view remembers when what is inside of it was
   really painted (`Place.since`), and how many places all of that moved since then (`Place.shift`), so the
   places inside stay right without going through them.
4. **A view that holds something that floats is not taken, nor the ones around it.** What floats is after
   everything else, so it would be lost. The rest has the same places as if nothing floated, and is taken. What
   is inside of a float is always painted again.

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
- A letter more in a field is one shape more before everything that comes after it, and nothing else moved.
  Without the third point all of it was painted again. In the same app, ten letters written and deleted went
  from 13.2 to 6.9 million instructions, in turns and four rounds. zui takes 3.8. The 27 lights went from 6.8
  to 5.6.
- The other two lists still have to start in the same place. A hit area says which stop it belongs to by its
  place in that list, and a box with a fill has one, so a box more still paints what is after it.

## Consequences

- The result is the same, shape by shape. The simulator compares each frame with one made from nothing.
- `Frame.taken_count` says how many were taken in the last whole frame.
- A list that scrolls gains nothing: everything in it moved.
- Each view takes 256 B, and it took 192.
