# ADR 0067: a long text is kept in sections

Status: accepted, 2026-12-22. Evidence: the checks `measure.a_long_text` and `simulation.sections.look_as_one_text`.
Closes: nothing.

## Decision

1. **A text of more than 512 bytes is kept in sections** of 256 bytes or more. A section ends only where a line
   and a paragraph end at the same time: a new line, a carriage return, U+0085 or U+2029.
2. **Only the sections that changed are shaped again.** Those of before and after the change are found by
   comparing the bytes and how they look, and keep their glyphs, wherever they are now.
3. **Each section remembers how many lines it has and how tall it is** at the last width. Painting, clicking and
   moving the cursor pass over whole sections until the one that they need.
4. **There are as many sections as blocks of glyphs,** so there is no new limit for an app to choose.
5. **Moving by letters and by words begins at the line of the cursor,** and not at the start of the text.

## Why

- A letter in a note of 2,000 lines took from 7.5 to 8.8 ms, because all of the text was shaped again. Now it
  takes 0.33 ms at the start, in the middle and at the end.
- Lines are not good pieces: one of a few letters has to be kept and compared as one of a page. With 256 bytes
  there are a few hundred in a note.
- Where a paragraph ends, neither the direction of the writing nor the shape of a letter depends on what comes
  after. The characters from U+001C to U+001E end a paragraph and not a line, so nothing is cut there.

## Consequences

- One paragraph is one section, however long it is. A letter in one of 60 KB shapes all of it.
- Inside of a long paragraph there are stops: for each 1,024 glyphs, the last line that starts there or before, with how
  many lines and how much height there are before it. Painting, clicking and moving the cursor begin at the last stop
  before what they need, so an arrow in a paragraph of 56 KB takes 1.3 million instructions and not 72 (ADR 0146).
- The app still says how the parts of the whole text look after each letter, and all of it is compared.
- The simulator draws each text twice, in small sections and in a single one, and both have to be the same.
