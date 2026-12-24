# ADR 0126: springs, patterns and images with a pose

Status: accepted, 2026-12-24. Evidence: `simulation.springs.ends_in_its_place`, `golden.patterns`,
`golden.posed_images`, and the tests of `core` and `runtime`.

Closes: nothing.

## Decision

1. **`Spring` is beside `Transition`**, and works as it: it lives in the state of a view and says its value at a
   time. It is the exact answer for a weight in a spring, so it does not depend on how many frames there are.
2. **An app says how long it takes and how much it bounces**, and not a stiffness, a damping and a mass. `go`
   gets them each time, so nobody can change them while it moves.
3. **It ends.** When less than a thousandth of the way can be left, its value is exactly its place.
4. **`Paint.pattern` is stripes or squares of one color** over the fill or the gradient of a box, within its
   border, and turns with it. It is one shape more, drawn by the shader.
5. **`Paint.pose` moves, scales and turns an image when it is painted.** The layout and the clicks do not know
   of it. One that only moves goes in whole pixels, and is as sharp as before. The pieces of a large one that
   turns are hard where they meet and soft at the edge of the image.
6. **The corners of an image are kept as those of any other shape**: the largest one, and how much smaller the
   others are. That leaves room for the pose in the 64 bytes of a shape.

## Why

- A spring that starts from the place alone makes a kink when a person changes their mind halfway.
- A list of views with a mass and a stiffness is hard to choose. A time and a bounce can be said by whoever
  designs.
- A pattern could be an image, but it would be made again for each size of its box and each scale of the screen.
- To turn an icon with the layout is not possible, and to make it larger pushes what is beside it.
- Without hard sides, the desktop would be seen between the pieces of a photo that turns.

## Consequences

- The numbers of the kinds of shapes after `inner_shadow` are one more than before, in the shaders too.
- A corner of an image that is not the largest one is within a 510th of what the app said. In the
  reference image of the round photos, two pixels changed by 3 of 255.
- An image that is drawn much smaller with `scale` is rougher than one whose box is smaller.
- GPUI turns only its SVG. Here it is every image, and neither a text nor a drawing of the app.
