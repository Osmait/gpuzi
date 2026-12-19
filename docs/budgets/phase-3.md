# Budget of phase 3: text

Written on 2026-12-19, before building it. On closing the phase, the last column gets the measurements.

The load is the list of 3,000 rows of phase 2, now with a real label of some 30 characters in each, and a
window of 1920 x 1080 full of small text: 240 columns and 60 lines, 14,400 glyphs. Every limit belongs to
`Limits`, so an app can ask for less.

| Resource | How it is worked out | Estimate | Limit | Measured |
| --- | --- | --- | --- | --- |
| Glyph atlas | 2048 × 2048 × 1 B. A glyph of 14 px takes some 300 B, so 13,000 fit | 4 MiB | 4 MiB | 4 MiB, reserved whole |
| Color atlas | 1024 × 1024 × 4 B. An emoji of 32 px takes 4 KiB, so 1,000 fit | 4 MiB | 4 MiB | 4 MiB, reserved whole |
| Shaped text kept | 3,000 labels × 32 glyphs × 16 B | 1.5 MiB | 2 MiB | 2 MiB, reserved whole |
| Shapes kept on our side | 14,400 glyphs and 2,000 boxes fit in 32,768 × 64 B | 2 MiB | 2 MiB | 2 MiB, reserved whole |
| Instances for the GPU | The same, twice: one for each frame in flight | 4 MiB | 4 MiB | 4 MiB, reserved whole |
| Uploads to the atlas | 100 new glyphs × 300 B in a frame | 30 KB | 256 KiB per frame | Not measured. It cannot pass the limit |
| Our memory after `init` | Nothing is reserved. The libraries for text may ask for it, and that needs a decision | 0 B | 0 B | 0 B, with two written exceptions |
| CPU, one label changes | Shaping 30 characters took 0.003 ms in `text_cost`, and 8 new glyphs 0.03 ms | Below 0.1 ms | 1 ms | 0.36 ms |
| CPU, a window of text appears | Shaping 14,400 glyphs that are in the atlas took 0.72 ms in `text_cost`. Directions and line breaks may double it | Below 2 ms | 6.06 ms | 2.7 ms |
| GPU, a window of text | 14,400 small quads. Phase 1 drew 1,000 rectangles in 0.06 ms | Below 0.5 ms | 6.06 ms | 0.03 ms |

The CPU times are the p99 of `zig build measure-text`, the worst of three runs on 2026-12-19, from the change
in the app to the instances for the GPU. The window has 60 lines of some 240 characters, of which 11,938
glyphs can be seen. The GPU time is from `zig build measure-glyphs`, the difference between a window with
14,400 glyphs and an empty one. Other programs were open, and the computer was almost idle.

| What changes | p50 | p99 |
| --- | --- | --- |
| Every line of the window | 1.95 ms | 2.68 ms |
| Every line, with nothing in the atlas, once | 3.39 ms | |
| Nothing, and the window is drawn again | 0.21 ms | 0.32 ms |
| One label of 3,000 | 0.24 ms | 0.36 ms |

## What the measurements say

- **Two estimates were too low.** A window of new text takes 2.7 ms and not 2, and one label 0.36 ms and not
  0.1. Both are inside their limits.
- What one label costs is painting the whole window again, because its text has another number of glyphs. It
  grows with the rows of the list. Skipping the rows that cannot be seen would remove most of it.
- The list where new glyphs wait has room for all of them, 2 MiB that this budget did not have. Memory that
  nobody touches is not taken from the computer.
- The tables of both atlases take some 1.2 MiB, and the heap for FreeType 4 MiB, which were not here either.
- Finding directions, scripts, lines and graphemes takes 0.4 to 0.7 ms for a window, by
  `zig build measure-unicode`.

## What could make this wrong

- The times for shaping were a guess until `experiments/text_cost` measured them, the same day. They do not
  include finding directions, scripts and line breaks.
- HarfBuzz and FreeType ask for memory when they like. Giving them a fixed piece may not be enough for
  every font, and then text has to fail without ending the app.
- A style, a node and a described element are already over the budget of phase 2. Text adds fields to them.
- Chinese, Japanese and Korean use thousands of different glyphs. An atlas of 13,000 may have to throw
  some away while the user scrolls.
- A glyph per subpixel position multiplies the atlas by up to four.
