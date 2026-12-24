# ADR 0117: what HarfBuzz answered is kept in a ring

Status: accepted, 2026-12-24. Evidence: `src/text/kept_glyphs.zig`, the tests of `src/text/fonts_test.zig` and
the check `simulation.composer.kept_glyphs`.

Closes: nothing.

## Decision

1. The last answers of HarfBuzz stay in memory that is reserved once: `FontLimits.kept_size`, 1 MiB unless the
   app says otherwise. With zero nothing is kept.
2. The key is all that decides an answer: the font, the direction, the script, the features, the text of the
   piece and the five letters on each side. It is compared byte by byte. The hash only says where to look.
3. What is oldest is written over. Using an answer does not make it newer.

## Why

ADR 0018 keeps the glyphs of a text while an element shows it. A row that comes back to the screen, or a word
that is in many rows, was worked out again each time.

- **Bytes and not a hash**, because a mistake here would show the letters of another text.
- **A ring and not a list by use**, because it needs nothing to be let go. What is lost is one more question to
  HarfBuzz each time that the ring goes around.

## Consequences

- A letter takes some 18 bytes, so the ring holds some 58,000 of them.
- An app that shows more text at once than the ring holds, and goes back and forth, finds nothing in it. Look at
  this again if one does.
- The random runs of the system `composer` are others than before.
