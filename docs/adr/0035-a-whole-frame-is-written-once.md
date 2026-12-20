# ADR 0035: a whole frame is written once

Status: accepted, 2026-12-20. Evidence: the system `frame` of the simulator and gui-bench.
Closes: nothing.

This takes the place of "When the scene is full" in ADR 0014, and of what it says about a second scene.

## Decision

1. **The whole window is written to a scene that nobody sees.** If the shapes, the hit areas and the clips
   fit, it takes the place of the one that is seen, with its hit areas and its stops. If not, the frame is
   refused and what is seen was never touched.
2. **A view that is painted alone is still counted first**, because it is written over what is seen.
3. **A refusal for lack of room says one more than there is.** Writing stops there, so nobody knows how many
   the whole frame needs.

## Why

A small change that moves something, such as a letter in a field or a menu that opens, puts the whole window
together again. It went through every shape twice: to count and to write. With a window and 3,000 orders,
that step took 81 µs at p50, and now it takes 38.

ADR 0014 said no to this because of the memory, when a scene was 512 KiB and the window was small. What it
takes now, with the default limits:

- **Reserved:** 2 MiB more for the scene and 0.4 for the hit areas.
- **Agreed:** the maintainer accepted it on 2026-12-20. The budget test allows 4 MiB for both scenes, where
  it allowed 2 for one.
- **Used:** only what is written, because the system gives a page when somebody touches it. The window of
  gui-bench shows 666 shapes, which are 42 KiB.

Another way stays inside the first limit: to write after what is seen in the same memory, and to count when
there is no room. It needs both ways of painting and a third one to choose.
