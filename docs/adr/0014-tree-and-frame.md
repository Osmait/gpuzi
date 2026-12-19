# ADR 0014: the retained tree and the states of a frame

Status: accepted, 2026-12-18. Evidence: the system `frame` of the simulator and `src/core/frame_test.zig`.
Closes: nothing.

ADR 0001 decided how the tree is kept and that a frame is prepared, validated and committed. This one
has what was missing to build it.

## Decision

1. **`validate` adds up, it does not replay.** `prepare` finds the old node of each element once and
   writes it down. `commit` follows the same notes, and frees everything before it takes anything, in all
   the views. So only the totals matter, and a frame is refused if and only if it does not fit.
2. **Marked views are described from the outside in.** A view that its parent leaves out is not asked. What
   it shows may have been destroyed.
3. **An element is the same one** when it has the same key and shows the same view. With neither, the n-th
   one continues the n-th one like it. Two siblings with the same key are not an error: the first keeps the
   node.
4. **A view that moves to another parent is opened again.** Nothing kept in the tree would be lost yet. A
   view in two places at once is a mistake in the app and ends the program.
5. **A shape is a place and a node.** The blocks of a view hold where its elements go, in its own
   coordinates, and how they look stays in the node. That is 28 bytes instead of 64.
6. **Painting counts first, and the tree may be ahead of the screen.** See below.
7. **A changed view is painted over what it had** when it takes the same room in the scene. If not, the
   whole window is composed again.
8. **Everything painted stops a click**, also when it answers nothing. A click goes to the last thing drawn
   at that point, and then to the nearest element around it with a handler.
9. **Hit areas are copied when a frame is submitted.** There is one list for the last frame built, two for
   the ones on their way and one for the one on screen. The scene needs no copies: the GPU takes it when
   the frame is submitted.
10. **A frame that is discarded and was the last one is offered again** with another number, without asking
    anybody for content.

## When the scene is full

What can be seen is only known after the layout, and the layout needs the links of `commit`. A bound that
`validate` could check is every shape of the tree, and it would refuse the list of 3,000 rows of the
budget, of which some forty are visible.

So after the layout the painting runs twice with the same code. The first time it only counts. If the
shapes, the hit areas or the clips inside clips do not fit, the frame is refused there, before anything is
written. The scene and the hit areas are still the old ones.

The tree and the positions of the layout are not: they already have the change. Nobody sees them, because
the only ways to read a frame are the scene and the hit areas. The consequences are:

- The next attempt does not describe those views again. It paints what the tree has.
- Closing a view and refusing the frame leaves its hit areas on screen. A click there names an entity that
  may be gone, which is dropped and counted as PLAN.md says.
- If something ever needs the position of an element, it must read it from what was painted.

## Why not something else

- Undoing the tree: the layout engine would have to undo its part too, and it keeps more than positions.
- A second scene that is swapped in: 512 KiB more, over the budget, to save one pass over the same shapes.

## Consequences

- A refusal names how many were needed when it gave up. The whole frame may need more.
- Inserting a row composes the whole window again, which is linear in the views that are open. ADR 0001
  already accepted that.
- The copies of the hit areas take 4 × 8,192 × 48 bytes, 1.5 MiB, which the budget of phase 2 did not
  foresee.
- **The memory of phase 2 is over its budget.** The style of the real layout takes 152 bytes, so a node
  takes 264 here, and the layout engine keeps 116 more. For 16,384 nodes that is 5.9 MiB, and the limit
  is 4. The engine had a copy of each style, which took the sum to 8.3 MiB, and no longer does (ADR
  0011). A described element takes 280 bytes, 4.4 MiB, and the limit is also 4. Going lower needs a style
  in fewer bytes, which changes how apps write it.
- An element with a negative size, or with something that is not a number, refuses the frame and names the
  view. So does a position further than 2^24. The layout would end the program, and the number may come
  from data of outside. A size that is only too big is accepted, and the layout cuts it.
- `core` marks the parent of a new node also when its links look the same, because the node may have taken
  the slot of the one that was there. It also calls `reset` on that slot. The layout interface asks for
  both, and **no check notices when they are missing**: the simulator passed without either one.
- Clips are limited to 32 inside each other, as in the scene. Passing it refuses the frame.

## Revisit if

- The layout engine can tell in advance how much will be visible.
- Measuring shows that composing the window is what a frame spends its time on.
