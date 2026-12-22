# Budget of phase 8: features

Written on 2026-12-21, before building it. On closing the phase, the last column gets the measurements.

The load is the editor of notes of G8.1 in a window of 1280 x 800: a list of 2,048 notes, a note of 2,000
lines with some 20 changes of style in each paragraph of 500 letters, a menu with a submenu open, a
tooltip, and a title bar that the app draws itself. Every limit belongs to `Limits`, so an app can ask for
less.

| Resource | How it is worked out | Estimate | Limit | Measured |
| --- | --- | --- | --- | --- |
| Another mouse button, elements | One handler more, of 24 B, in what an element says about its keys: 512 of them | 12 KiB | 512 elements | As worked out: `Keys` takes 216 B, and 24 of them are this |
| Another mouse button, CPU | A press walks from the element outwards, once | Below 0.01 ms | 32 views deep | 0.7 ms for all of moving there, the press, the release and escape, with the frames that open and close a menu |
| A menu and its submenu, GPU | A surface for each, as in phase 6: 240 x 320 px x 4 B x 3 images | 1.8 MiB | 4 popups open | Not measured alone: the driver keeps the images |
| A menu, nodes | 20 entries of 4 nodes of 344 B: the box, the mark, the name and the shortcut | 27 KiB | 64 entries | As worked out, with 384 B for each node: 30 KiB |
| A tooltip | One timer that is started again when the pointer goes to another element, and one popup | 1 timer | 1 for each window | As worked out. The pointer going over a button and off takes 0.28 ms with its two frames |
| Parts of a text with their own style | Where each one ends, its color, size, family, lines and handler: 48 B | 192 KiB for 4,096 | 4,096 in a window | 64 B each: 256 KiB for 4,096 |
| Letters of several styles | A letter does not say its style: the part it is in does | 0 B more | 16 B for each letter | As worked out |
| Shaping a paragraph of 500 letters and 20 styles | A field of 10,000 letters took 2.5 ms, so 500 take 0.13 ms, and each change of font starts another run | 0.25 ms, when it changes | 1 ms | 0.57 ms with everything: the key, the shaping with 40 parts and the frame |
| An ellipsis | One letter more for each family, shaped once | 0 B for each text | One for each text | As worked out |
| Scroll on both axes | Where it is and how far it goes, once more: 16 B x 256 | 4 KiB | 256 elements | 136 B for each element that scrolls, with both axes: 34 KiB |
| Control of the window | A request when the app asks, and none in a frame | 0 per frame | 1 per change | None in a frame (`windows.controls`) |
| A title bar of our own | 10 nodes of 344 B, described again only when the title or the focus changes | 3.4 KiB | What `Limits` gives | As worked out, with 384 B for each node |
| A gradient, GPU | The second color goes where the border color was and the angle in the parameter that is free | 0 B more | 64 B per primitive (D4) | As worked out |
| Four corners, GPU | One byte for each, in quarters of a point, where the name of a glyph goes | 0 B more | 64 B per primitive (D4) | As worked out, but as how much smaller than the largest each one is (ADR 0047) |
| A border for each side, GPU | Up to four boxes more, only in the elements that ask for it | 256 B for each | The primitives of a frame | 64 B: one shape more has the four sides (ADR 0047) |
| Fills, memory | Three corners, a color, an angle and four widths more in each node: some 40 B x 16,384 | 640 KiB | 1 MiB | 52 KiB: 1,024 elements in a store of their own, and nothing in the others (ADR 0047) |
| Grid, memory | Up to 16 rows and 16 columns of 8 B, in a store of their own: 64 grids | 16 KiB | 64 grids | 268 B each, 17 KiB for 64, and 34 KiB more in the engine |
| Grid, CPU | Two passes, one for each axis, over the same children as flex | As flex, twice | 1 ms for 1,000 nodes | 0.27 ms for 1,000 items (ADR 0048) |
| SVG, room to read one | 4,096 points of 8 B and as many edges of 16 B | 96 KiB | A larger drawing is refused | 84 KiB for drawings of up to 256 pixels wide, and only in an app with room for drawings; 0.8 KiB kept for each icon in the middle case, of 8,623 |
| SVG, CPU | An icon of 32 x 32 is drawn once for each size, and then it is a picture | Below 0.5 ms | Never inside a frame: it comes through the queue (D6) | Reading, 16 µs in the middle case, is outside of any frame. Drawing, 21 µs at 32 pixels, is in the first frame that shows a size, as with letters (ADR 0049): below 0.5 ms in 99.9 % of the icons, and 2.0 ms in the worst |
| Our memory after `init` | Nothing is reserved later | 0 B | 0 B | 0 allocations after the first frame, with letters, styles, a menu and a new note. The window of the notes takes 29 MiB before it |

- The largest cost is that of the fills, and every node pays it. If it passes its limit, what few elements
  have goes to a store of its own, as the keys did.
- What is not known yet: whether one byte is enough for a corner at scale 2, how the caret behaves at the
  edge between two sizes of letter, and how much of SVG the icons of a desktop use. Each one is tried
  before the code that depends on it.
- A title bar of our own needs a compositor that draws none to be tried. Hyprland draws none either, so it
  is enough to see it, and a second compositor [K8] says whether it is asked for as it should.

What building it showed, measured on 2026-12-21 in ReleaseFast, without a screen or a GPU:

- With 2,048 notes, an arrow in the list takes 0.64 ms with its frame, and a step of the wheel 0.59 ms for
  two frames.
- A note of 2,000 lines, 67 KB with 2,000 parts, is late: an arrow takes 4.1 ms and a letter 20 ms, because
  all of it is shaped again. ADR 0050 left that for later (ADR 0067).
- Before measuring, an arrow in that note took 19 ms: each line looked for its parts from the first one. Now
  each walk goes on from where it was.
- A window that scrolled to show the caret drew for ever, and so did one that changed and changed back
  before its frame. The `frame` system of the simulator now checks that nothing is wanted without a change.
