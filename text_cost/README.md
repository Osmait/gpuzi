# What does text cost?

The budget of phase 3 has times for shaping that nobody measured. This measures them with the libraries
of the system, before anything is built on them. It also looks at how they use memory, because our own
code may not ask for any after `init`.

## Criteria, written before the code

| Question | Accepted if |
| --- | --- |
| One label of 30 characters changes | Below 0.1 ms at p99, with its glyphs already drawn once |
| A window of 14,400 glyphs appears, with its glyphs in the atlas | Below 4 ms at p99 |
| A glyph of 14 px that was never seen | Below 0.1 ms at p99, so that 40 new ones fit in a frame |
| Memory asked by FreeType while it runs | All of it through our allocator |
| Memory asked by HarfBuzz while it runs | None once a buffer is warm. If not, how much and how often |

If one fails, the design has to change before phase 3 goes on: shaping less, keeping results, or doing it
outside the frame.

Fonts: Noto Sans, Noto Sans Arabic and Noto Color Emoji, as installed.

## Results

`zig build run`, on 2026-12-19, with HarfBuzz 15.2.0, FreeType 2.15.0 and Fontconfig 2.18.4 on a Ryzen 5
5600X. Three runs gave the same within a few percent; this is one of them. Other programs were running.

| What | p50 | p99 | Calls to the heap |
| --- | --- | --- | --- |
| A label of 30 characters, Latin and Vietnamese | 1.8 µs | 2.6 µs | 0 |
| A label of 30 characters, Arabic | 4.7 µs | 6.5 µs | 0 |
| A window of 60 lines of 240, 14,166 glyphs | 608 µs | 724 µs | 2, to make the buffer grow |
| A new glyph of 14 px, without hinting | 1.5 µs | 4.1 µs | 0, and 1.4 to our allocator |
| A new glyph of 14 px, with light hinting | 3.5 µs | 9.6 µs | 1,904 in 1,000 glyphs, 307 KB |
| An emoji of 136 x 128 | 51 µs | 82 µs | 10 for each one, 48 KB |
| Find the first of 190 fonts with a character | 0.1 µs | 4.6 µs | 0 |

Once, while starting: 6.4 ms to open Fontconfig with 1,475 fonts, and 7.2 ms to sort them. Opening a font
took between 0.06 and 0.8 ms, and around 100 calls to the heap.

## Verdict

| Question | Result |
| --- | --- |
| One label changes | Passes: 0.006 ms, 15 times below |
| A window of 14,400 glyphs | Passes: 0.72 ms, 5 times below |
| A new glyph | Passes: 0.004 ms |
| FreeType asks only our allocator | **Only without hinting.** The light one uses HarfBuzz, and an emoji uses libpng. Both go to the heap |
| HarfBuzz asks for nothing once warm | Passes |

## What it does not show

- Finding the script and the direction of each piece, and where lines break. HarfBuzz was given whole texts
  of one script.
- Making an emoji smaller, and sending glyphs to the GPU.
- Whether text without hinting looks good enough at 14 px on a screen of scale 1. Somebody has to look.
