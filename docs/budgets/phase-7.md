# Budget of phase 7: desktop

Written on 2026-12-21, before building it. On closing the phase, the last column gets the measurements.

The load is the Map of a maintenance app, its main screen, in a window of 1280 x 800, its smallest being 1100 x 700:
the rail and the header that every screen shares, a treemap of up to 40 tiles with an icon, a name and a
size in each, and the list of a folder of up to 2,048 entries, while a scan of the disk sends its progress.
Beside it, a second window of 640 x 480 of the same app, such as a confirmation. Every limit belongs to
`Limits`, so an app can ask for less.

| Resource | How it is worked out | Estimate | Limit | Measured |
| --- | --- | --- | --- | --- |
| A second window, GPU | Its swapchain: 3 images of 640 x 480 x 4 B | 3.5 MiB | 4 windows | Not measured: the driver does not say it for each window |
| A second window, its atlases | Each window has its own two, as the first one, so a small window asks for small ones: 1,024 x 1,024 for letters at 1 B, and 512 x 512 for pictures at 4 B | 2 MiB on the GPU, and as much in memory | What the app gives each window | With its primitives and its swapchain, 2.8 MiB of private memory the first time that it opens, in a window of 1920 x 1080 |
| A second window, its primitives | One buffer for each frame in flight: 2 x 32,768 x 64 B, as the first one | 4 MiB | What `Limits` gives each window | In the row above |
| A second window, CPU memory | A frame of its own, with the limits that the app gives it. The store of entities is one for all | As a frame of the same limits | What the app asks | 15 MiB from `init` on, for an app that says that it may open one, whether it does or not |
| Wayland, each window | A surface, its xdg surface, its toplevel, a viewport and a fractional scale. The connection, the seat, the clipboard and the input method are one for the app | 5 objects | 4 windows | Not counted |
| An event, which window | The window that it is for, in the event: one byte | 1 B more | 4 windows | 1 B: a `u8` |
| A frame of one window, while another is idle | Only the window that changed is described and painted. The idle one asks for no frame | 0 for the idle one | 0 | No frame of either in 1 s with both at rest |
| The treemap, nodes | 40 tiles, each a box with an icon, a name and a size: 4 nodes of 344 B. The overview has 16 at most | 55 KiB | What `Limits` gives | Not counted. 40 tiles and 2,048 entries fit in the 4,096 nodes of the app |
| The list of a folder | Only the rows that are seen are described, as in phase 4: some 30 of 2,048 | 30 rows of 3 nodes | 2,048 rows | Not counted |
| Icons of 12 x 12 and titles of 5 x 7 | Bitmaps of the app, each drawn once into the atlas of pictures at the size of the screen, tinted when painted | 25 icons of 24 x 24 x 4 B at scale 2: 56 KiB | What is left of the atlas | Not measured apart |
| A tint | The color of the element multiplies the picture, not only its alpha. The shader does one multiplication more | 0 B | 0 B | 0 B |
| Progress of a scan | A thread of the app writes a line into a channel of its own, a pair of sockets, at most 10 times per second | 10 events per second while it scans | 0 at rest | Not measured |
| A click on a tile, CPU | The Map is described again, and its layout runs. The budget of phase 6 expects a click on a control below 0.1 ms, and the Map has several times as many nodes as the gallery | Below 0.5 ms | 1 ms | 0.41 ms, 0.44 ms in the slowest 5%, from the click to the commit |
| A scroll of the list, CPU | One step in 100,000 rows took 0.17 ms in phase 4 | Below 0.3 ms | 1 ms | 0.27 ms, 0.69 ms in the slowest 1%, from the frame callback to the commit |
| Our memory after `init` | The room of every window that the app may open is reserved in `init`. A closed window leaves its room for the next one | 0 B | 0 B | The same 92.8 MiB (PSS) each of three times that the second window closed |

- The largest new costs are the swapchain and the atlases of each window. An app with one window pays
  nothing more.
- What is not known yet: whether the code of the app that reads the system works with Zig 0.17 as it is,
  and how many of its icons are in themes with SVG only. gpuzi reads PNG alone (ADR 0040); the app draws
  icons of apps only on the screen of processes, which is not part of this phase.

## How it was measured

Taken on 2026-12-21 with fakeland, a compositor without a screen that times each frame from outside: 60
Hz, a GeForce RTX 5060 Ti, the governor in `powersave`, and other programs in a third of the processor.
**It is a check of the budget, not the final measurement**, which comes after phase 9 (ADR 0037).

- The Map was in its worst case, `/usr/lib` in a window of 1280 x 800: 40 tiles and a list of 2,048
  entries. The click changes the tile that is chosen, 60 times. The list scrolled 3,000 px in 3 s, 180
  frames, and none was late.
- The second window is the one of `examples/windows.zig`. The compositor gave it its whole output,
  1920 x 1080, so its swapchain is larger than the one of the estimate.
- An app that may open two windows takes 90 MiB (PSS) with one open, and `counter`, which has only one,
  75. The room of a window that may never open is the largest cost here that an app can avoid.
- The first time that a program runs it takes some 80 MiB more, 158 instead of 75 for `counter`. It
  happened with two programs and not when they ran again, which fits a driver that compiles the shaders
  when it has not kept them. That cause was not checked.
