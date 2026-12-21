# Budget of phase 7: desktop

Written on 2026-12-21, before building it. On closing the phase, the last column gets the measurements.

The load is the Map of Upkeep, its main screen, in a window of 1280 x 800, its smallest being 1100 x 700:
the rail and the header that every screen shares, a treemap of up to 40 tiles with an icon, a name and a
size in each, and the list of a folder of up to 2,048 entries, while a scan of the disk sends its progress.
Beside it, a second window of 640 x 480 of the same app, such as a confirmation. Every limit belongs to
`Limits`, so an app can ask for less.

| Resource | How it is worked out | Estimate | Limit | Measured |
| --- | --- | --- | --- | --- |
| A second window, GPU | Its swapchain: 3 images of 640 x 480 x 4 B | 3.5 MiB | 4 windows | |
| A second window, its atlases | Each window has its own two, as the first one, so a small window asks for small ones: 1,024 x 1,024 for letters at 1 B, and 512 x 512 for pictures at 4 B | 2 MiB on the GPU, and as much in memory | What the app gives each window | |
| A second window, its primitives | One buffer for each frame in flight: 2 x 32,768 x 64 B, as the first one | 4 MiB | What `Limits` gives each window | |
| A second window, CPU memory | A frame of its own, with the limits that the app gives it. The store of entities is one for all | As a frame of the same limits | What the app asks | |
| Wayland, each window | A surface, its xdg surface, its toplevel, a viewport and a fractional scale. The connection, the seat, the clipboard and the input method are one for the app | 5 objects | 4 windows | |
| An event, which window | The window that it is for, in the event: one byte | 1 B more | 4 windows | |
| A frame of one window, while another is idle | Only the window that changed is described and painted. The idle one asks for no frame | 0 for the idle one | 0 | |
| The treemap, nodes | 40 tiles, each a box with an icon, a name and a size: 4 nodes of 344 B. The overview has 16 at most | 55 KiB | What `Limits` gives | |
| The list of a folder | Only the rows that are seen are described, as in phase 4: some 30 of 2,048 | 30 rows of 3 nodes | 2,048 rows | |
| Icons of 12 x 12 and titles of 5 x 7 | Bitmaps of Upkeep, each drawn once into the atlas of pictures at the size of the screen, tinted when painted | 25 icons of 24 x 24 x 4 B at scale 2: 56 KiB | What is left of the atlas | |
| A tint | The color of the element multiplies the picture, not only its alpha. The shader does one multiplication more | 0 B | 0 B | |
| Progress of a scan | A thread of Upkeep writes a line into a channel of its own, a pair of sockets, at most 10 times per second | 10 events per second while it scans | 0 at rest | |
| A click on a tile, CPU | The Map is described again, and its layout runs. The budget of phase 6 expects a click on a control below 0.1 ms, and the Map has several times as many nodes as the gallery | Below 0.5 ms | 1 ms | |
| A scroll of the list, CPU | One step in 100,000 rows took 0.17 ms in phase 4 | Below 0.3 ms | 1 ms | |
| Our memory after `init` | The room of every window that the app may open is reserved in `init`. A closed window leaves its room for the next one | 0 B | 0 B | |

- The largest new costs are the swapchain and the atlases of each window. An app with one window pays
  nothing more.
- What is not known yet: whether the code of Upkeep that reads the system works with Zig 0.17 as it is,
  and how many of its icons are in themes with SVG only. gpuzi reads PNG alone (ADR 0040); Upkeep draws
  icons of apps only on the screen of processes, which is not part of this phase.
