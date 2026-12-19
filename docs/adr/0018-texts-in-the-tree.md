# ADR 0018: texts in the tree, and letters on the screen

Status: accepted, 2026-12-19. Evidence: the system `frame` of the simulator, `src/core/texts_test.zig`,
`src/runtime/text_test.zig` and `zig build measure-text`.
Closes: nothing.

ADR 0015 chose the libraries. This says where a text lives, when it is worked out again, and who knows the
pixels of the screen.

## Decision

1. **A text is a leaf of the tree.** An element has `text`, and then nothing else inside. Its bytes are
   copied while the view is described, so an app may write them in a buffer of its own stack.
2. **Glyphs are kept, bytes are not.** A text that has the same bytes and the same family keeps its glyphs.
   What is compared is a hash of 64 bits and the length. The size, the color and the alignment do not
   change them, because lengths are kept in em.
3. **Preparing a text can refuse the frame, and nothing after it can.** The new glyphs wait in a list of
   their own until `commit`. They are kept in blocks of 16, so again only the totals matter (ADR 0014).
4. **Lines are not kept.** They are worked out from the glyphs each time that the layout or the painting
   asks for them. A glyph remembers whether a line may end after it.
5. **`core` knows no fonts.** Something outside turns bytes into glyphs (`TextMaker`). The simulator uses
   letters that are all equal, so its model can work out where each one goes in its own slow way.
6. **`core` knows no pixels either.** Its scene has `named_glyph`: a font, a glyph, a size and a place, in
   the units of the app. `runtime` changes each one for a picture of the atlas, drawn at the size that it
   has on that screen.
7. **A letter starts at a quarter of a pixel, on a whole line.** Four drawings of each letter make the
   spaces between them look even. A line at a fraction of a pixel would only blur it.
8. **A letter that does not arrive in time is left out**, and the app asks for another frame at once. The
   window never waits for the atlas.
9. **The first character of a group decides its font.** If the family lacks it, the fonts of the computer
   are asked in their order. A space stays with the word before it. What nobody has is an empty box.
10. **A text stops a click**, as anything else that is painted.

## Why not something else

- Keeping the bytes: comparing them is exact, but they take as much as the glyphs and nothing else reads
  them until there is a text field.
- Keeping the lines: one more list of unknown length for each text. Working them out takes a few
  nanoseconds for each glyph.
- Glyphs that are placed in `core` already in pixels: moving a window to a screen of another scale would
  need all the texts again.

## Consequences

- Two different texts with the same hash and length would look the same. It is once in 2^64.
- The list where new glyphs wait has room for all of them, 2 MiB. Most of it is never touched.
- One text with another number of glyphs paints the whole window again, which is 0.3 ms with 3,000 rows.
- A text does not say yet where each byte is. The text field of phase 4 will need it.
- There is no ellipsis and no maximum of lines.
- A word wider than its box sticks out, as in CSS.

## Revisit if

- Lists with long texts spend their time working out lines.
- Apps need a font for each word of a text.
