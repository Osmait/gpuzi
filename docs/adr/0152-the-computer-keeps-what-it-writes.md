# ADR 0152: the computer keeps what it writes for the graphics card

Status: accepted, 2026-12-29. Evidence: `golden.growing_in_flight`, and the numbers below, measured in a chat app
with a GeForce RTX 5060 Ti and in `measure-glyphs`.
Closes: nothing.

It changes point 3 of ADR 0004, which wrote the instances straight into the memory of the graphics card.

## Decision

1. **The shapes of a frame are written to memory of the computer, with a cache,** and the card reads them from
   there. The pixels of new letters and the frames of videos too. Where there is no such memory, any that both see.
2. **That memory is as large as what it had to hold, and not as the limits.** The shapes start with room for 2,048
   and take twice as much each time that there are more. The videos grow in steps of 1 MB. It stays that large.
3. **It grows only in a slot that the card has finished with,** and what was recorded for that slot is recorded
   again.

## Why

ADR 0004 measured a card that works: 33,000 shapes in each frame, one frame after the other. An app is not like
that. It draws some 1,500 shapes and rests, and a card that rests makes its link slower: here to 2 GB in a second, of
the 8 it can. Whoever writes to its memory waits for that link, and it was the main thread.

| In that app | Bytes | Written to the card | To the computer, with a cache |
| --- | --- | --- | --- |
| Scrolling a chat | 72 KB | 12 µs | 2.1 µs |
| The mouse over a list | 72 KB | 18 µs | 2.4 µs |
| Going to another chat | 99 KB | 66 µs | 3.4 µs |
| Writing | 95 KB | 62 µs | 3.3 µs |

Of all the cycles of the program that is 6, 10, 16 and 16 %. Memory of the computer without that wish took 6 to 9
µs. Writing only the shapes that changed took 7 to 27: the letters of what moves are most of them.

The card now waits for the link instead of the main thread. In the app its frame takes the same within the noise,
between 5 µs less and 14 more. With 14,400 letters in a frame it takes 0.18 ms more and the CPU 0.12 less. With
32,640, 0.44 more and 0.26 less. That is more than the 0.30 ms that ADR 0004 allowed for one side, and accepted: both
together lose 0.18, in a frame that no app has shown yet.

The room of a video was reserved whole, twice. A page of that app that takes a third of its room held 24 MB.

## Consequences

- Memory that the card reads stays in memory whole, so it counts as memory of the app. That is why it grows.
- The first frame with more shapes than any before reserves memory, once for each slot.
- A Mac shares its memory with its card. Nothing changes there.
- Only one card was tried. One inside of the processor has a single memory, which is all of these at once.
