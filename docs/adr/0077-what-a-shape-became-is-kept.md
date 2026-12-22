# ADR 0077: what a shape became is kept

Status: accepted, 2026-12-22. Evidence: the checks `kept_equals_painted_again` and `nobody_is_left_out` of the
system `ink` of the simulator, with seven faults, the reference images, and the times below.
Closes: nothing.

## Decision

1. **Each window keeps the shapes that it showed last and what each one became in pixels.** `KeptInk` compares
   the new ones with them, bit by bit, and works out only those that are different.
2. **When shapes come or go in the middle, those after them are still known.** The free places of the lists are
   where that happened last, so writing in the same place moves nothing.
3. **A letter is used again only if its place in the atlas still has it.** Each glyph that gets a place has a
   number that no other ever has, and a kept letter remembers it. Nobody has to say that a letter left, that the
   graphics card was lost or that a frame was given up. Each atlas has a number too, because a window that closes
   and opens again has another one.
4. **A kept letter counts as used by the frame,** as one that was looked for. So the oldest ones still leave.
5. **Images and drawings are asked for each time,** because they depend on the time and on what else is there. So
   is a letter that did not arrive. With another scale everything is worked out again.

## Why

- Every frame looked for every letter in a table, by a key of 128 bits, also when one letter had changed.
- Marking at once everything that the last frame used is less work, and it was the first idea. Then a letter that
  went away with a scroll would never leave the atlas, and an image that moves would fill it.

- A step of `measure-dashboard` with 12 ms of rest before each event, lowest median of four to six turns, and the
  same app in gui-bench, from the input to the commit, median of three turns with other programs running:

| | Shapes to pixels | The step without a screen | gui-bench |
| --- | ---: | ---: | ---: |
| A letter, before | 45 µs | 95 µs | 0.35 ms |
| A letter, now | 15 µs | 67 µs | 0.30 ms |
| Mouse over a row, before | 18 µs | 27 µs | 0.25 ms |
| Mouse over a row, now | 8 µs | 18 µs | 0.17 ms |

- The study that proposed it asked for 0.030 ms less in a letter. It is 0.028 without a screen and 0.05 in
  gui-bench, which is what the table shows, so it stays.
- Changing the size of the window moves every shape, so there it only adds the comparison: 6 µs of 1.7 ms.

## Consequences

- Room is reserved for the largest scene of each window: 137 B for each shape, 4.3 MiB with the limits that there
  are by default. Only what is used is written (ADR 0072): 86 KiB with 640 shapes.
- Whoever adds a kind of shape that depends on something besides itself has to treat it as an image in
  `KeptInk.paint_again`.
- An app without texts, images or drawings does not use it: its boxes cost less than comparing them.
