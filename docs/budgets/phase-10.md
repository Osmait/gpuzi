# Budget of phase 10: content

Written on 2026-12-22, before building it. The last column was measured on the same day, with `zig build
measure-chat` and with a photo of 1600 x 1200 read five times, on the computer of the maintainer.

The load is a chat in a window of 1280 x 800, with 100,000 messages of one to thirty lines, a chart of 4,096
points and twenty photos of 1600 x 1200. Every limit belongs to `Limits`, so an app can ask for less.

| Resource | How it is worked out | Estimate | Limit | Measured |
| --- | --- | --- | --- | --- |
| Rows of any height, memory | Nothing for each row: only those that are described are measured. Where the list is and what its rows measure in the middle case, for each thing that scrolls | 128 B x 256: 32 KiB | The 256 things that scroll in a window; any count of rows | 392 B x 256: 98 KiB, more than the guess and nothing for each row |
| Rows that are described | The window divided by the lowest row that the app expects, and a group more on each side: 800 / 40 + 16 | 36, and twice that near the end | What fits in the descriptions of a window | A whole window of the chat has from 84 to 106 elements |
| A step of the wheel in a list like that, CPU | The rows that enter are laid out and shaped: 2 or 3 of 30 lines, and the rest is painted again | 0.5 ms | 1 ms | 0.16 ms, and 1.2 ms in the worst 1 % the first time that photos and the chart are seen. 0.23 ms after that |
| A message that grows, as when it is being written, CPU | One text is shaped again, and the list stays at its end | 0.3 ms | 1 ms | 0.31 ms, 0.39 ms in the worst 1 % |
| A path, memory | A point has 8 B, and a curve is cut into lines | 4,096 points x 8 B x 3 frames: 96 KiB | 16,384 points in a window | 12 B for each point of each shape, and 10 KiB of pixels for the chart. The room for twice 21,000 points is reserved, because what is on the screen stays until the next scene (ADR 0060) |
| A path, CPU | It is cut into lines when it is described, and only its place changes when it scrolls | 0.1 ms for 4,096 points | 0.5 ms | **0.69 ms, over the limit,** the first time (0.16 ms since ADR 0068). After that only its words are looked at. Left for the phase that tunes |
| A path, graphics card | Not known. It depends on how the edges are made smooth, which an experiment decides | - | 1 ms for the chart at 1280 x 400 | Not measured. A line is 118 rectangles more |
| A photo, memory | Its pixels, 4 B each: 1600 x 1200 | 7.3 MiB each | What `Limits` gives the images | 7.3 MiB, or 0.46 MiB at a quarter |
| Reading a photo, memory | A progressive JPEG needs its coefficients, 2 B for each sample; a WebP its last picture | 5.5 MiB while it is read | The room that the app gave, or it is refused | JPEG 2.7 MiB and 8.2 MiB when it is progressive, over the guess. WebP 2.8 MiB with loss, and 9.3 MiB without it |
| Reading a photo, time | It is read outside of the frame, by whoever loads it | 40 ms for 1600 x 1200 | It never makes a frame late | JPEG 9.7 ms, progressive 14.7 ms. WebP 27 ms with loss, and 22 ms without it |
| A picture that moves | One frame at a time, painted over the last one, and one timer | 2 pictures of its size | 0 wakes when it is not seen | 2 pictures and its file. 0 wakes when it is not seen |
| Our memory after `init` | Nothing is reserved later | 0 B | 0 B | 0 B |

- The height of a text is only known after its layout. So a list like this can never say how tall it is, only
  guess it from the rows that it has seen. What cannot be a guess is where the rows that are seen are.
- How to paint a path was not known when this was written. The experiment decided: the processor works out
  the edges in strips, and they go to the atlas of the letters (ADR 0060).
- How much of WebP is needed. Its two kinds, with and without loss, are two different formats that share a
  name. Both are in use, so both are read.
