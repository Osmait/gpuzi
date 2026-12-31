# ADR 0161: the graphics card works out long lines

Status: accepted, 2026-12-30. Evidence: `golden.cut_lines_in_flight`, the lines of the `strips` simulator, which are
also made of their cuts, `cut lines: they look as the ones that are worked out here`, a mistake of
`tests/faults.zon`, and the numbers below.
Closes: nothing.

## Decision

1. **Who draws only says where each piece of a line goes.** A piece is cut at the strips of four rows, and each cell
   that it may touch gets a place in the sheet of the line, as before. No pixel is worked out.
2. **The graphics card marks the samples inside of each cut** in an image with 128 bits for each pixel, the same
   samples of ADR 0157, and counts them into the atlas. From there on nothing is different: the strips, the shapes that
   are remembered and the shader that paints them are the ones there were.
3. **The threads of ADR 0158 write the cuts where the graphics card reads them.** Nothing is copied.
4. **Only for what pays.** It has to be a line of 8 pixels or less, in a frame with enough words for several threads,
   on a graphics card with its own memory and `logicOp`. Everything else is worked out by the processor.
5. **The processor is always there.** Without room for the cuts, with too many pieces, until the pipelines are made, in
   the first image, on a Mac and without memory for the image of the samples, a line is worked out as before.
6. **It takes nothing until an app draws such a frame.** Then a thread makes the pipelines, and all the windows share
   one image of 8 MB.

## Why

A chart that changes is a new line in each frame. Working out its pixels was three quarters of what the charts of the
comparison asked of the processor, and the only number where GPUI was better.

| Twelve charts of 36 lines that change in each frame | Worked out here | Now | GPUI 0.3 |
| --- | ---: | ---: | ---: |
| Processor, of one core | 57 % | 37 % | 49 % |
| A frame, ms | 3.33 | 2.48 | 7.83 |
| One frame of each hundred, ms | 3.90 | 2.83 | 8.55 |
| Memory of the graphics card, MB | 50 | 58 | 110 |

On an RTX 5060 Ti. Marking and counting take the graphics card 0.65 ms of each of those frames. Boxes around whole
pieces instead of cuts were tried first: the processor does less, and the card has nine times as many pixels to look at.

## Consequences

- A pixel may differ by a sample from the one that the processor makes, so both have their own key in the atlas.
- The first time ever that a computer runs them, the driver takes some 70 MB more to translate the shaders, until the
  app ends. It keeps the result on disk.
- With `logicOp` missing, or a card that shares the memory of the computer, nothing is faster than before. The second
  could be: nobody has measured it.
