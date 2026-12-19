# Budget of phase 3: text

Written on 2026-12-19, before building it. On closing the phase, the last column gets the measurements.

The load is the list of 3,000 rows of phase 2, now with a real label of some 30 characters in each, and a
window of 1920 x 1080 full of small text: 240 columns and 60 lines, 14,400 glyphs. Every limit belongs to
`Limits`, so an app can ask for less.

| Resource | How it is worked out | Estimate | Limit | Measured |
| --- | --- | --- | --- | --- |
| Glyph atlas | 2048 × 2048 × 1 B. A glyph of 14 px takes some 300 B, so 13,000 fit | 4 MiB | 4 MiB | |
| Color atlas | 1024 × 1024 × 4 B. An emoji of 32 px takes 4 KiB, so 1,000 fit | 4 MiB | 4 MiB | |
| Shaped text kept | 3,000 labels × 32 glyphs × 16 B | 1.5 MiB | 2 MiB | |
| Shapes kept on our side | 14,400 glyphs and 2,000 boxes fit in 32,768 × 64 B | 2 MiB | 2 MiB | |
| Instances for the GPU | The same, twice: one for each frame in flight | 4 MiB | 4 MiB | |
| Uploads to the atlas | 100 new glyphs × 300 B in a frame | 30 KB | 256 KiB per frame | |
| Our memory after `init` | Nothing is reserved. The libraries for text may ask for it, and that needs a decision | 0 B | 0 B | |
| CPU, one label changes | Shaping 30 characters took 0.003 ms in `text_cost`, and 8 new glyphs 0.03 ms | Below 0.1 ms | 1 ms | |
| CPU, a window of text appears | Shaping 14,400 glyphs that are in the atlas took 0.72 ms in `text_cost`. Directions and line breaks may double it | Below 2 ms | 6.06 ms | |
| GPU, a window of text | 14,400 small quads. Phase 1 drew 1,000 rectangles in 0.06 ms | Below 0.5 ms | 6.06 ms | |

## What could make this wrong

- The times for shaping were a guess until `experiments/text_cost` measured them, the same day. They do not
  include finding directions, scripts and line breaks.
- HarfBuzz and FreeType ask for memory when they like. Giving them a fixed piece may not be enough for
  every font, and then text has to fail without ending the app.
- A style, a node and a described element are already over the budget of phase 2. Text adds fields to them.
- Chinese, Japanese and Korean use thousands of different glyphs. An atlas of 13,000 may have to throw
  some away while the user scrolls.
- A glyph per subpixel position multiplies the atlas by up to four.
