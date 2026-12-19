# ADR 0015: the libraries for text, and what stays ours

Status: accepted, 2026-12-19. Evidence: `experiments/text_cost`.
Closes: nothing.

The plan already had HarfBuzz, FreeType and Fontconfig in its closed list. This says what each one does, how
it may use memory, and who splits a text into pieces.

## Decision

1. **HarfBuzz** turns a piece of text with one font, one script and one direction into glyphs. Its buffer is
   reserved in `init`, and then it asks for no memory.
2. **FreeType** draws each glyph once, **without hinting** and with the memory that we give it. Hinting
   would move the outlines to whole pixels, and it uses the heap behind our back.
3. **Fontconfig** gives the list of fonts in order of preference, once, while the app starts. Looking for a
   font that has a character is a search in that list.
4. **Two written exceptions** to "nothing is reserved after `init`". Opening a fallback font asks for some
   100 pieces of memory, and there is a limit on how many fonts are open. Drawing a color emoji asks
   libpng for 48 KB, which are given back before the next one.
5. **Directions, line breaks and what the user sees as one character are ours**, with tables made from the
   files of Unicode and checked against its official tests (K2).

## Why

- A label of 30 characters takes 0.003 ms and a window full of text 0.72 ms. Keeping shaped text is still
  worth it, because a frame should not repeat work, but nothing has to leave the frame.
- Fontconfig needs 14 ms to start. That is too much for a frame and nothing for a start.
- For Unicode, FriBidi covers only the directions, and ICU brings tens of megabytes. Neither is in the closed
  list. The three rules are sets of tables with small machines, and Unicode publishes the exact answers.

## Consequences

- Text at scale 1 looks softer than with hinting. If it is not good enough at 14 px, this decision opens
  again.
- The tables depend on a version of Unicode. A tool makes them, and the version is written in them.
- Emoji come as pictures of one size and have to be made smaller.
- Fonts that are added while the app runs are not seen until it starts again.

## Revisit if

- The maintainer finds the text blurry on a screen of scale 1.
- A common system has its emoji only as vector layers (COLRv1), which this does not draw.
