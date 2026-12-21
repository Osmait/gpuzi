# Budget of phase 8: features

Written on 2026-12-21, before building it. On closing the phase, the last column gets the measurements.

The load is the editor of notes of G8.1 in a window of 1280 x 800: a list of 2,048 notes, a note of 2,000
lines with some 20 changes of style in each paragraph of 500 letters, a menu with a submenu open, a
tooltip, and a title bar that the app draws itself. Every limit belongs to `Limits`, so an app can ask for
less.

| Resource | How it is worked out | Estimate | Limit | Measured |
| --- | --- | --- | --- | --- |
| Another mouse button, elements | One handler more, of 24 B, in what an element says about its keys: 512 of them | 12 KiB | 512 elements | |
| Another mouse button, CPU | A press walks from the element outwards, once | Below 0.01 ms | 32 views deep | |
| A menu and its submenu, GPU | A surface for each, as in phase 6: 240 x 320 px x 4 B x 3 images | 1.8 MiB | 4 popups open | |
| A menu, nodes | 20 entries of 4 nodes of 344 B: the box, the mark, the name and the shortcut | 27 KiB | 64 entries | |
| A tooltip | One timer that is started again when the pointer goes to another element, and one popup | 1 timer | 1 for each window | |
| Parts of a text with their own style | Where each one ends, its color, size, family, lines and handler: 48 B | 192 KiB for 4,096 | 4,096 in a window | |
| Letters of several styles | A letter does not say its style: the part it is in does | 0 B more | 16 B for each letter | |
| Shaping a paragraph of 500 letters and 20 styles | A field of 10,000 letters took 2.5 ms, so 500 take 0.13 ms, and each change of font starts another run | 0.25 ms, when it changes | 1 ms | |
| An ellipsis | One letter more for each family, shaped once | 0 B for each text | One for each text | |
| Scroll on both axes | Where it is and how far it goes, once more: 16 B x 256 | 4 KiB | 256 elements | |
| Control of the window | A request when the app asks, and none in a frame | 0 per frame | 1 per change | |
| A title bar of our own | 10 nodes of 344 B, described again only when the title or the focus changes | 3.4 KiB | What `Limits` gives | |
| A gradient, GPU | The second color goes where the border color was and the angle in the parameter that is free | 0 B more | 64 B per primitive (D4) | |
| Four corners, GPU | One byte for each, in quarters of a point, where the name of a glyph goes | 0 B more | 64 B per primitive (D4) | |
| A border for each side, GPU | Up to four boxes more, only in the elements that ask for it | 256 B for each | The primitives of a frame | |
| Fills, memory | Three corners, a color, an angle and four widths more in each node: some 40 B x 16,384 | 640 KiB | 1 MiB | |
| Grid, memory | Up to 16 rows and 16 columns of 8 B, in a store of their own: 64 grids | 16 KiB | 64 grids | |
| Grid, CPU | Two passes, one for each axis, over the same children as flex | As flex, twice | 1 ms for 1,000 nodes | |
| SVG, room to read one | 4,096 points of 8 B and as many edges of 16 B | 96 KiB | A larger drawing is refused | 84 KiB for drawings of up to 256 pixels wide, and only in an app with room for drawings; 0.8 KiB kept for each icon in the middle case, of 8,623 |
| SVG, CPU | An icon of 32 x 32 is drawn once for each size, and then it is a picture | Below 0.5 ms | Never inside a frame: it comes through the queue (D6) | Reading, 16 µs in the middle case, is outside of any frame. Drawing, 21 µs at 32 pixels, is in the first frame that shows a size, as with letters (ADR 0049): below 0.5 ms in 99.9 % of the icons, and 2.0 ms in the worst |
| Our memory after `init` | Nothing is reserved later | 0 B | 0 B | |

- The largest cost is that of the fills, and every node pays it. If it passes its limit, what few elements
  have goes to a store of its own, as the keys did.
- What is not known yet: whether one byte is enough for a corner at scale 2, how the caret behaves at the
  edge between two sizes of letter, and how much of SVG the icons of a desktop use. Each one is tried
  before the code that depends on it.
- A title bar of our own needs a compositor that draws none to be tried. Hyprland draws none either, so it
  is enough to see it, and a second compositor [K8] says whether it is asked for as it should.
