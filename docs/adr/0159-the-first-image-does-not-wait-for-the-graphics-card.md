# ADR 0159: the first image does not wait for the graphics card

Status: accepted, 2026-12-30. Evidence: every reference image, which is painted without the card and compared too, a
test of `src/runtime/loop.zig`, two of `src/gpu/painter.zig`, and the numbers below.
Closes: nothing.

## Decision

1. **While the device opens, the processor paints the first frame** in memory that the compositor sees too
   (`src/platform/lent_image.zig`), and the window shows it. When the device is there it draws the same frame over it,
   and all the others.
2. **`src/gpu/painter.zig` is the shader again, in Zig.** What it paints is the same as what the card draws, up to 2 of
   255 in each color, and `zig build golden` compares both for each reference image.
3. **What it cannot do well it leaves to the card,** and that window waits as before: a video, letters with stripes,
   pixels that are not in this frame, colors of P3, and more work than 24 times the whole image.
4. **Only in Wayland.** X11, macOS and Windows open as before.

## Why

ADR 0083 opens the device while the first view is made. The view is ready after 17 ms and the device after 141, and
those are of the driver: 70 for its instance and 50 for the device. Nothing that was tried makes them less: neither its
cache on disk, nor only one driver, nor the images of the window at the same time.

Milliseconds from the start until the window is seen, the median of 2 to 5 starts in turns, with an RTX 5060 Ti:

| App | Before | Now | GPUI 0.3 |
| --- | ---: | ---: | ---: |
| Empty | 194 | 64 | 258 |
| A table of 100,000 rows that change | 210 | 65 | 314 |
| 12 charts | 215 | 71 | 309 |
| A page of photos | 289 | 89 | 345 |
| A board | 240 | 114 | 709 |

## Consequences

- The app hears the mouse and the keys when the device is open, as before. Until then it only shows itself.
- The image takes 8 MB in a window of 1920 × 1080, until the compositor gives it back.
- A change in a shader has to be made in the painter as well. `zig build golden` fails without it.
