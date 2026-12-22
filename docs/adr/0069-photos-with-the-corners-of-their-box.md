# ADR 0069: an image has the corners of its element, and is smooth when it is larger

Status: accepted, 2026-12-22. Evidence: the check `golden.photos_round_and_larger` and
`src/runtime/images_test.zig`.
Closes: nothing.

## Decision

1. **An image is cut by the corners of its element,** with nothing to ask for. Inside a padding the corners are
   smaller by as much, so that both have the same middle.
2. **The processor cuts them when it makes the pieces of the image,** with the same formula as the shader has
   for boxes. An image with round corners is also cut through its middle, so that no piece has more than one corner.
3. **An image that is larger than its file goes from one pixel to the next in a straight line.** One that is
   smaller is the average of what it covers, as before.

## Why

- In the shader each picture would need its whole box and four corners, which do not fit in the 64 bytes of a
  primitive (ADR 0004). A piece with one corner is only a radius more in the key of the atlas.
- A corner of a photo and the one of the box behind it cover each pixel equally, so no line is seen between
  them.

## Consequences

- A radius that is animated draws the pieces with corners again in each frame. The others stay.
- An image of a few large pixels, such as one of an old game, is smooth too. There is no way to ask for squares.
- An SVG with round corners is drawn four times, once.
