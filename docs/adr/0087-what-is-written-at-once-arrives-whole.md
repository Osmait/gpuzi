# ADR 0087: what is written at once arrives whole

Status: accepted, 2026-12-23. Evidence: `src/runtime/written.zig`, `src/runtime/field_test.zig`,
`tests/faults/typing.zig`.
Closes: nothing.

## Decision

1. **A text that an input method writes at once is one text for a field.** It still goes through the queue in
   pieces of 16 bytes, and each one says whether it is the first, the last or in the middle. The runtime puts
   them together and runs the handler once.
2. **An element asks for it with `Keys.takes_whole`**, and reads the text with `context.told()`. Without it,
   `on_text` runs once for each few bytes, as before. The fields of the library ask for it.
3. **Half of a text is never written.** One of more than 3 KiB is left out, with a warning that does not say
   what it was. So is one that loses its first piece, and one that does not fit in the field.

## Why

- A flag has 8 bytes and a `Typed` carries 7. Written in two parts before another flag, the first half joined
  the letters of the other one.
- What did not fit replaced what was selected with half of the new text, which ADR 0025 calls a text that
  looks right and is not.
- An event with room for 3 KiB would make each place of the queue that large. A text beside the queue would
  need rules for when it may be used again.

## Consequences

- A recording says the part of each piece in two bits that were always zero, so the older ones are still read,
  and an older gpuzi refuses a new one only if it has such a text.
- An app with an element of its own that writes changes nothing, and has the old behavior until it asks.
