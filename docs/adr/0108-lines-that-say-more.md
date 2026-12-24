# ADR 0108: lines that say more, and fonts that are asked for more

Status: accepted, 2026-12-24. Evidence: the texts of the system `frame` of the simulator, with the faults
`last_half_of_a_line_too_wide`, `pale_part_painted_whole` and `wave_painted_straight`; the reference image
`dashes`; tests in `src/scene/scene.zig`, `src/core/texts_test.zig` and `src/text/fonts_test.zig`.
Closes: nothing.

## Decision

1. **`Text.Marks.cuts_middle`** keeps both ends of a line that does not fit. The first letters get half of the
   room, and the last ones get what those leave.
2. **`Text.Part.under` and `through`** say the color and the thickness of the line under a part and of the one
   through it, and whether it is a wave.
3. **`Text.Part.opacity`** makes a part paler, whatever its color is.
4. **`Paint.is_dashed`** makes the border of dashes. Each quarter of the edge has a whole number of them, from
   the middle of one side to the middle of the next one.
5. **`FontFamily.features`** turns on and off what a font can do, by its name in OpenType.
   **`FontFamily.fallbacks`** says which families are asked first for the characters that a font lacks.

## Why

GPUI has all of these. A wave under a word that is wrong and a dashed place to drop something are what people
expect, and an app could not draw either of them well by itself.

- **No new kind of shape.** A rectangle and a border had one number of the four that nobody used. A wave is a
  rectangle with that number, and a dash is a border with it. The instance is still 64 bytes.
- **Dashes by quarters** have no seam, whatever the radius of each corner is. Counted around the whole edge,
  the last dash meets the first one wherever they fall.
- **The two halves are one row.** Clicking, selecting and the areas of the links go over the letters of a row
  from left to right. Those of the second half are there with the room of the "…" before them.

## Consequences

- An opaque border hides the edge of what is inside, and one of dashes does not. The inside then reaches the
  outer edge, and is seen between two dashes, as on the web.
- Features belong to a family, not to a text. Digits that are all as wide are one more family in the list,
  with the same name.
- The "…" itself cannot be another text. GPUI allows it. Nobody has asked for it.
