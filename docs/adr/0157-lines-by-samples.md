# ADR 0157: a line is drawn by samples, and a frame brings as much as it needs

Status: accepted, 2026-12-30. Evidence: the tests of `src/scene/pieces.zig`, two of `src/runtime/drawings_test.zig`,
the systems `strips` and `gpu` of the simulator, and the numbers below.
Closes: nothing.

## Decision

1. **A line is drawn as the pieces that it is made of**: a box for each part and a triangle, or a few, for each
   corner. A pixel has 128 samples, one bit for each, and a piece sets the bits that are inside of it. How much of the
   pixel is covered is how many bits there are.
2. **What is filled goes on as before**, by adding up its edges. It has no pieces that lie over each other.
3. **The memory for the new pixels of a frame grows** when two frames in a row had no bytes for a letter or a shape:
   from `upload_bytes`, 256 KB, to twice as much each time, until `upload_bytes_max`, 4 MB. It does not shrink.
4. **When not even that is enough for 60 frames in a row, the log says so.**

## Why

A frame that needs more than 256 KB of new pixels left the rest for the next one. That is right when a window opens. But
twelve charts that change all the time need 650 KB in each frame, so the next one had its own, and seven of the twelve
were always empty. Nothing said so.

A line with many points is most of what a chart costs. Its outline has two edges for each part and two more for each
corner, and each edge is worked out where it is and where it ends. A box is known at once, sixteen rows of samples at a
time. And what two pieces cover is covered once, without looking at which way each edge goes.

The shapes of two apps, all of them new in each frame, on one core of a Ryzen 5 5600X:

| | By edges | By samples |
| --- | ---: | ---: |
| 48 shapes of 12 charts, 1,300 points each line, ms | 10.4 | 6.05 |
| 158 curves of a map of nodes, ms | 3.2 | 1.29 |
| 870 curves of the same map from far away, ms | 9.6 | 3.97 |

How far each pixel is from the exact one, of 255, as the root of the mean of the squares:

| | By edges | By samples |
| --- | ---: | ---: |
| A line of noise | 1.5 | 1.4 |
| Curves | 6.0 | 6.3 |
| A line that is almost flat | 0.3 | 1.8 |

## Consequences

- A line that is almost flat has 16 levels of each side of it instead of 255. Nobody sees a step of 1.8 of 255.
- An app that shows no more than 256 KB of new pixels in each frame takes the memory that it took.
- What an app may bring of its images in a frame does not grow: they come in pieces, and more of them would make the
  frame late.
