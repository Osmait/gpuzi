# ADR 0158: several threads for the shapes of an image

Status: accepted, 2026-12-30. Evidence: two tests of `src/runtime/drawings_test.zig`, the whole apps with hardly any
room, which use it always, and the numbers below.
Closes: nothing.

## Decision

1. **The shapes of a frame are worked out before it is painted**, by the thread of the app and up to three others,
   `helpers` in `Ui.Options.drawings`. Then the frame is painted by the thread of the app alone, in its order as
   always, and it finds there what it would have worked out.
2. **Only from 8,192 words of drawings on**, `ahead_words`. Below that nobody is woken, and no thread starts before the
   first time.
3. **Never more threads than half of what the computer has.** Two that share a core do little more than one.
4. **What a helper cannot do is left out**, as a shape with no room, and is worked out when it is painted. So a helper
   decides nothing: neither what is refused, nor what leaves, nor what waits.

## Why

A chart that changes in each frame has new shapes in each one, and nothing that is kept is good for it. ADR 0157 made
them cost less, and twelve charts of 1,300 points still took 8.35 ms, nearly all of it for shapes. They depend on
nothing but themselves.

| 12 charts, all of them new in each frame | One thread | With three helpers | GPUI 0.3 |
| --- | ---: | ---: | ---: |
| Typical frame, ms | 8.35 | 3.33 | 7.94 |
| One of each hundred, ms | 9.34 | 3.90 | 8.92 |
| Processor, of one core | 51 % | 57 % | 49 % |

It is on a Ryzen 5 5600X. The whole costs a little more, because of waking them up, and is ready much sooner.

The result is the same with and without help, bit by bit: the pixels, the strips, where they are in the atlas and what
is refused. So the simulator, which has only one thread, still says what an app does.

## Consequences

- An app with large drawings has up to three more threads, which sleep while nothing is drawn.
- What they need is reserved at the start, as all the rest (ADR 0008): some 5 MB with the usual limits. It takes memory
  only when it is used, and the charts take 2 MB more. To need less, the sums of what is filled and the marks of a line
  are now in the same place, because no shape has both.
- `helpers = 0` leaves everything as before.
- An image of a window that is painted for a test or for a file gets help too.
