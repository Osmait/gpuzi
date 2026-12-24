# ADR 0060: what an app draws freely is worked out in strips, by the processor

Status: accepted, 2026-12-22. Evidence: the system `strips` of the simulator, `golden.paths` and
`src/runtime/drawings_test.zig`.
Closes: nothing.

## Decision

1. **`builder.open_drawing(element, space)` returns a pen.** It writes outlines of lines, curves and arcs,
   and `pen.paint` ends one and says its fill and its line. The next one goes over it. Children of the
   element go over the drawing.
2. **`space` is how many numbers the element measures across and down,** so a chart is written in its own
   units and follows the size of its element without knowing it. The width of a line is always in points.
   Without `space` the numbers are points.
3. **The processor works out how much of each pixel is covered, and only where that changes.** The drawing
   is cut in strips four pixels tall. Between two edges one column stands for the whole length of a strip.
   A smooth chart of 1280 x 400 is 118 strips and 10 KiB, and not half a megabyte.
4. **Those columns go to the atlas of the letters,** as one more entry for each shape. So they leave when
   they are not used, come back after a device is lost, and work in the popups, without other code for it.
   The shader has one more kind of shape, which also mixes the two colors of a gradient.
5. **A shape is remembered by its outline, its line and its size in pixels.** Another color, another place
   or a scroll take what was there. That is why a drawing starts on a whole pixel.
6. **The words of a drawing stay in the core until another scene is published.** A change that does not fit
   leaves the last scene on the screen, and it still names them.
7. **What is too much is left out, and nothing is reserved later.** A shape of more than 4,096 pixels on a
   side, or whose strips do not fit, is not shown, and `Drawings.refused_count` says so. More points than
   `drawing_words` refuse the frame, as with any other limit. More edges than fit only take longer.
8. **A line stops having dashes after 16,384 of them,** or a tiny dash along a huge line would never end.

## Why not something else

- **The whole picture in the atlas,** as an SVG has it, is ready and simple. For a chart it is 512 KB that
  travel each time that a point changes, more than a frame may bring.
- **The edges tested in the shader** need no pixels at all. But the work is each pixel by each edge, so the
  processor would have to sort the edges by place anyway, and nobody could check it without a graphics card.
  It was not built and not measured.
- **Triangles** need another pipeline and smooth edges of their own, and what is seen depends on how the
  card samples them.

## Consequences

- A letter of more than 512 pixels, which no atlas would hold, is painted in this way from its outline. An
  emoji of that size stays at 512, because its font has only pictures.
- A shape that changes in each frame is worked out in each frame. A smooth line of 4,096 points takes
  0.69 ms on the machine of the maintainer, over the 0.5 ms of the budget, and one that is all noise takes
  17 ms. It is left for the phase that measures and tunes (ADR 0037).
- Where two pieces of a line overlap, a pixel on their edge may be painted a little more than it should.
- The lines of SVG are drawn by the same code (`src/scene/edges.zig`). The simulator found a hole there in
  wide lines with short pieces, which icons had too.
