# ADR 0044: a text has parts that look different

Status: accepted, 2026-12-21. Evidence: the checks of U12.
Closes: nothing.

## Decision

1. **A `Text` keeps being one string, and `Text.parts` says what looks different inside it.** Each part
   is a range of bytes with what changes there: family, size, color, fill, a line under it, a line through
   it, and who hears its clicks. They go in order and do not overlap. What a part does not say is as in
   the rest of the text. The list is copied, so it may be a temporary.
2. **The size of a part is in times the size of the text.** Glyphs, lines, caret and widths stay in the
   units of the text, so a glyph still takes 16 bytes and a text of one style costs what it did.
3. **Only the family and the size of a part cut the shaping.** Changing a color, a fill, a line or a
   handler keeps the glyphs. Two parts of the same family and size are shaped together, so letters
   still join across a change of color.
4. **A line is as tall as its largest part**, and all its letters stand on the same baseline.
5. **Weight and slant belong to the family**, as Fontconfig sees them: bold is another family of the app.
   `FontFamily.is_italic` is new for this.
6. **The letters of a part with a handler are an area of their own**, over the one of the element. Its clip
   cuts it, and the pointer shows a hand over it.
7. **`Text.Style.has_ellipsis` ends in "…" a line that does not fit.** It is for a text that does not wrap
   and has no caret. It is cut after a whole letter, never after a space, and on the left when the line
   reads from right to left. Such a text may be as narrow as its "…".
8. **`Element.scroll` is now a pointer, copied like `keys`.** The list of parts made the description of an
   element 16 bytes larger, and 16,384 of them passed the 6 MiB of their budget. Very few elements
   scroll, and each one paid 28 bytes for it.

## Why

- A list of runs, each one with its own string, makes selection, search and the caret work over pieces. With
  ranges they go on working over one string, as they did.
- Browsers and GPUI also put the style beside the string. GPUI lets a run change its font and its color but
  not its size.

## Consequences

- `.scroll = .{}` is now `.scroll = &.{}`.
- A part that is clicked cannot be reached with the keyboard. An app that needs it gives the same action
  another way, such as a button or a shortcut. Phase 9 needs an answer for screen readers [U18].
- The selection covers the spaces at the end of a line. The fill and the lines of a part do not.
- There are 4,096 parts for a window. A file with colors for each word shows only the lines that are seen,
  as `open_rows` does.

## What changed in the plan

`simulation.text.styles` was reserved for this. The system `text` checks the rules of Unicode and never
makes a glyph, so it could not prove it. Two checks take its place, and nothing is left out:
`simulation.composer.styles`, with real fonts, and `simulation.frame.styles`, where a slow model
works out every letter, line and area again.
