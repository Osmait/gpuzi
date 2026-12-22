# Budget of phase 10: content

Written on 2026-12-22, before building it. On closing the phase, the last column gets the measurements.

The load is a chat in a window of 1280 x 800, with 100,000 messages of one to thirty lines, a chart of 4,096
points and twenty photos of 1600 x 1200. Every limit belongs to `Limits`, so an app can ask for less.

| Resource | How it is worked out | Estimate | Limit | Measured |
| --- | --- | --- | --- | --- |
| Rows of any height, memory | Nothing for each row: only those that are described are measured. Where the list is and what its rows measure in the middle case, for each thing that scrolls | 128 B x 256: 32 KiB | The 256 things that scroll in a window; any count of rows | |
| Rows that are described | The window divided by the lowest row that the app expects, and a group more on each side: 800 / 40 + 16 | 36, and twice that near the end | What fits in the descriptions of a window | |
| A step of the wheel in a list like that, CPU | The rows that enter are laid out and shaped: 2 or 3 of 30 lines, and the rest is painted again | 0.5 ms | 1 ms | |
| A message that grows, as when it is being written, CPU | One text is shaped again, and the list stays at its end | 0.3 ms | 1 ms | |
| A path, memory | A point has 8 B, and a curve is cut into lines | 4,096 points x 8 B x 3 frames: 96 KiB | 16,384 points in a window | |
| A path, CPU | It is cut into lines when it is described, and only its place changes when it scrolls | 0.1 ms for 4,096 points | 0.5 ms | |
| A path, graphics card | Not known. It depends on how the edges are made smooth, which an experiment decides | - | 1 ms for the chart at 1280 x 400 | |
| A photo, memory | Its pixels, 4 B each: 1600 x 1200 | 7.3 MiB each | What `Limits` gives the images | |
| Reading a photo, memory | A progressive JPEG needs its coefficients, 2 B for each sample; a WebP its last picture | 5.5 MiB while it is read | The room that the app gave, or it is refused | |
| Reading a photo, time | It is read outside of the frame, by whoever loads it | 40 ms for 1600 x 1200 | It never makes a frame late | |
| A picture that moves | One frame at a time, painted over the last one, and one timer | 2 pictures of its size | 0 wakes when it is not seen | |
| Our memory after `init` | Nothing is reserved later | 0 B | 0 B | |

- The height of a text is only known after its layout. So a list like this can never say how tall it is, only
  guess it from the rows that it has seen. What cannot be a guess is where the rows that are seen are.
- What is not known yet: how to paint a path. It can be drawn once into the atlas by the processor, as SVG
  is, or its edges can go to the graphics card. The first one is ready and is slow for what is large or
  moves. An experiment decides it before the code, with an ADR.
- How much of WebP is needed. Its two kinds, with and without loss, are two different formats that share a
  name. Both are in use, so both are read.
