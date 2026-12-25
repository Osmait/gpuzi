# ADR 0033: blocks of views that nobody sees

Status: accepted, 2026-12-20. Evidence: the system `frame` of the simulator and `zig build measure-dashboard`.
Closes: nothing.

This takes the place of the first case in point 4 of ADR 0030. The rest of it still holds.

## Decision

1. **How far a view reaches counts the views inside it.** So a view or a block of shapes with other views
   inside can be skipped like any other, without looking at any of them.
2. **A view that reaches further than before tells the ones around it**, up to the first one that already
   reached that far. One that reaches less tells nobody: to think that something is seen when it is not only
   costs time. The ones around it correct that when they are painted again.
3. **Who was skipped in a block does not know where it is.** Each view remembers the last time that the
   whole window was put together and somebody came by. A view that changes and was not there then is not
   painted alone: the whole window is put together.
4. **A view with others inside is not painted alone if it skips blocks**, because the views in those blocks
   would go on believing that they are where they were.

## Why

ADR 0030 skipped the 3,000 orders of gui-bench one by one, and twice in each frame: to count and to write.
In a profile of the app while it scrolls, 55 of each 100 samples were there. Now they are skipped eight at
a time, and their memory is not read.

- With a window, opening the menu went from 0.53 to 0.28 ms and scrolling from 0.35 to 0.19 ms per frame.
- Putting the whole window together is cheap now, so points 3 and 4 may ask for it without care.
- A tree over the blocks would skip more at once. With 3,000 rows there are 375 blocks, and going through
  them no longer shows in the profile.

## Consequences

- A row with something for the keyboard, something that scrolls, a clip or a caret is still never skipped,
  and now neither are the ones around it. Since [ADR 0140](0140-rows-that-hear-keys-are-passed-over.md) only
  what floats and a caret or something selected are.
- The memory of a view grows by twelve bytes.
