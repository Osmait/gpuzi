# Budget of phase 6: widgets

Written on 2026-12-20, before building it. On closing the phase, the last column gets the measurements.

The load is the gallery of G6.1 and a screen like the main one of a maintenance app, in a window of 1920 x 1080: 100
icons of the desktop of 32 px, every control in each of its states, a menu open, four small charts of 120
points, 100 boxes that move at once, and, apart from it, a text area with 10,000 lines of 80 letters.
Every limit belongs to `Limits`, so an app can ask for less.

| Resource | How it is worked out | Estimate | Limit | Measured |
| --- | --- | --- | --- | --- |
| Atlas of images, GPU | One more atlas beside the two of glyphs: 2048 x 2048, 4 bytes | 16 MiB | 16 MiB | |
| 100 icons in the atlas | 32 x 32 x 4 B each, and twice as many texels at scale 2 | 400 KiB, 1.6 MiB at scale 2 | What is left of the atlas | |
| Decoding a PNG, room | The largest image fits the atlas: 2048 x 2048 x 4 B, and a row more for the filters | 16 MiB | 16 MiB. Larger images are refused | |
| Decoding an icon, CPU | Some 3 KB of zlib and 4 KiB of pixels | Below 0.05 ms | Never inside a frame: it comes through the queue (D6) | |
| The gallery, nodes | About 60 controls, each a view of 3 to 8 nodes of 332 B | 160 KiB | What `Limits` gives | |
| A click on a control, CPU | One view is described and painted again. The mouse over a row of gui-bench, with 3,000 orders, took 0.23 ms | Below 0.1 ms | 1 ms | |
| An open menu, GPU | Its own surface: 240 x 320 px x 4 B x 3 images | 0.9 MiB | 4 open at once, 4 MiB | |
| Opening a menu | Asking the driver for images took 2 to 13 ms (ADR 0034). The images of a closed popup are kept for the next one | 5 ms the first time, below 0.5 ms after | 6.06 ms from the second time | |
| The shape of the pointer | A request when it changes, none in a frame | 0 per frame | 1 per change | |
| 100 boxes that move, CPU per frame | Painted again without asking the app. A step of scroll with 3,000 rows took 0.17 ms in gui-bench | Below 0.3 ms | 1 ms | |
| Transitions that run | From, to, start, length and node: 32 B each | 32 KiB for 1,024 | 1,024 | |
| At rest after an animation | Nothing is due, so the window sleeps, as today | 0.04 ms of CPU per second | No frame | |
| A line of 120 points | A segment is a turned box: 119 primitives of 64 B | 7.4 KiB, 30 KiB for four | The 65,536 primitives of a frame | |
| A turn | `name` serves only glyphs that never reach the GPU, so the angle fits in it | 0 B more | 64 B per primitive (D4) | |
| Text area, room | 10,000 lines of 80 B, reserved with the area | 800 KB | What the app asks | |
| Text area, undo | As in the field: enough for any change of the whole text | 800 KB | As much as the text | |
| A letter in the text area | In phase 4 a field of 10,000 letters took 2.5 ms, shaping all of them again. The area shapes the line that changed | Below 0.1 ms | 1 ms | |
| Our memory after `init` | Nothing is reserved later | 0 B | 0 B | |

- The atlas of images is the largest new cost. An app without images may ask for no atlas at all.
- What is not known yet: how fast `std.compress.flate` inflates, and whether a turned box with round
  corners looks right with distances in the one pipeline. Both are measured first, before the code
  that depends on them.
