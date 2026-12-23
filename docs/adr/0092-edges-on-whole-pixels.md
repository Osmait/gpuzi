# ADR 0092: the edges of a box are on whole pixels

Status: accepted, 2026-12-23. Evidence: the tests of `src/scene/scene.zig` and `src/runtime/images_test.zig`, and
the check `golden.edges`.
Closes: nothing.

## Decision

1. **Each edge of a box goes to the closest whole pixel, and its size is what is between them.** The same for a clip
   and for an image. It is done in one place, when the units of the app become pixels (`edges_in_pixels`).
2. **A box has one pixel at least,** so a thin line does not come and go while it moves.
3. **Three kinds of box keep their place between pixels:** one that turns, a shadow, and the inside of a box that is
   under an opaque border (ADR 0047).
4. **What moves goes from pixel to pixel too.** The letters and the images inside of it already did (ADR 0018).
5. **A border is painted over the inside of its box,** as in CSS, with a gradient and without one. So a border of a
   color with alpha looks the same on both, also when the mouse takes the gradient away.

## Why

- Two boxes that meet inside a pixel cover a part of it each, and what is behind shows through. On a screen with
  one and a quarter pixels for each unit, rows of 33 units had a dark line at six of seven joints.
- Rounding the corner and the size apart, as images did, leaves a gap of a whole pixel now and then.
- Making each box a little larger hides the line, and paints twice where a box has alpha.

## Consequences

- Of two boxes with the same size, one may have a pixel more than the other on a screen with a fraction. A line of
  one unit has one pixel or two there.
- The width of a border is not rounded, so its inner edge may still be soft.
- A box with a border of a clear color is now painted up to its edge. Before, a plain one lost what the border took.
