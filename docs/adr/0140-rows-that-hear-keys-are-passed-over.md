# ADR 0140: rows that hear keys are passed over

Status: accepted, 2026-12-25. Evidence: the tests `frame: rows that clip, scroll or hear keys are passed over when
nobody sees them` and `frame: a view may gain, lose and move what hears keys among others that nobody sees` of
`core`, and the systems `frame` and `focus` of the simulator, which know the order of the stops by themselves.

Closes: nothing.

This takes the place of the first consequence of [ADR 0033](0033-blocks-of-views-that-nobody-sees.md). Only what
floats, and a text with a caret or something selected, are always painted.

## Decision

1. **The stops of the keyboard are a list of the tree, and not of what is seen.** They are gathered when a view is
   described, before anything is painted, and what is painted says where in that list its stop is. A frame that is
   refused leaves the list that was seen.
2. **A clip reaches as far as its box.** Each block of shapes remembers the outermost clip that starts in it and goes
   on. Who passes over it, and then has to stop inside, goes back to where it starts.
3. **The reach of a block and of a view says how many clips are open in it at the most.** So clips that are too deep
   are refused also where nobody sees them.

## Why

- Rows that a person may choose with the keys are the usual ones. A list of 1,000 of them painted all of them in each
  step of the wheel, and copied all of their stops for each frame.
- What the tab key does next depends on all the rows, also on those that nobody sees. That is why they were painted,
  and a list that the wheel does not change says it for nothing.

## Consequences

- A block keeps two numbers more, and a view the place of its stops.
- A frame that describes something walks the shapes of the views that changed once more.
- What grows with the rows that exist is their layout, and painting again the view that has them, as with rows without
  keys.
