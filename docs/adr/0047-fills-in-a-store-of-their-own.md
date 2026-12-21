# ADR 0047: gradients, corners and sides are in a store of their own

Status: accepted, 2026-12-21. Evidence: `golden.fills`, and the `frame` system with its faults.
Closes: nothing.

## Decision

1. **`Element.paint` says what few elements have**: a gradient, a radius for each corner and a border for
   each side. It is copied, as `keys` and `scroll` are, and a window has room for 1,024 of them.
2. **A primitive stays at 64 bytes.** The largest radius goes where the only one went, and how much smaller
   each corner is, as one byte for each, where the name of a glyph was.
3. **There are two shapes more in the shader: a gradient and a frame.** A box with a gradient or with sides is
   those two, one over the other. Every other box is still one rectangle, also with four corners.
4. **Under an opaque border, the inside goes to its middle.** Both edges in the same place would let the
   color of the inside be seen around it.
5. **Where two sides of different width meet, the inner corner is an ellipse**, as in a browser.
6. **The colors of a gradient are mixed already multiplied by their alpha**, so one that fades to nothing
   does not turn gray on the way.
7. **`hovered_fill` takes the place of the whole gradient** while the mouse is over the element.
8. **What an element remembers during a frame lost 4 bytes**, which is what the pointer needed to stay in the
   6 MiB of the budget.

## Why

- 40 bytes in each of 16,384 nodes are 640 KiB for what very few have. The store takes 52 KiB.
- A part of the largest radius needs no scale, and is as exact in a large box as in a small one. The
  quarters of a point that the budget proposed end at 63 pixels.
- Four boxes for four sides, as the budget proposed, do not follow a round corner.

## Consequences

- A gradient has two colors. One of three is two boxes, one beside the other.
- A border has one color for all its sides, and a side takes no room: the padding does.
- No noise is added, so a dark gradient over a large area may show steps.
