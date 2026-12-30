# ADR 0155: a shape is kept without its place

Status: accepted, 2026-12-30. Evidence: the check `same_somewhere_else` of the system `strips` of the simulator with
the faults `moved_shape_is_another` and `shape_out_of_its_reach`, two tests of `src/runtime/drawings_test.zig`, the
reference images, and the numbers below.
Closes: nothing.

## Decision

1. **Each shape of a drawing is worked out from its own corner**, on a whole pixel, and not from the one of the
   drawing. What it became is found again when it moves by whole pixels, inside of the drawing or with it.
2. **Its points go to the nearest of 256 places across and down a pixel** (`Grid`). Without that, the same curve
   somewhere else would have numbers that are almost the same, and another key.
3. **Only the box that a shape may reach is gone through**: its points, and as far as its line goes around them.
4. **Of a large shape, what is seen is worked out**, in steps of 1,024 pixels, so that scrolling it does not do it
   again each time. What was over 4,096 pixels from the corner of its drawing was not shown before.
5. **Strips out of sight are not sent**, and nothing is painted out of the box of the drawing, as before.

## Why

An app with 2,000 boxes and 3,000 curves, made the same with GPUI, was the only one of eight pairs where gpuzi was
slower. The curves are one drawing, so all the ones in sight were worked out again in each frame, and each of them went
through the size of the whole drawing.

Three rounds in turns, medians. The time is what the main thread takes for a frame, in milliseconds:

| | Before | Now | GPUI |
| --- | ---: | ---: | ---: |
| Moving the map by whole pixels, the frame in the middle | 7.78 | 0.29 | 2.05 |
| The slowest 1 % | 11.28 | 0.64 | 2.76 |
| Processor | 40.6 % | 2.1 % | 12.2 % |
| Moving it by parts of a pixel, the frame in the middle | 6.20 | 1.80 | 1.96 |
| The slowest 1 % | 11.01 | 2.78 | 2.57 |
| Processor | 40.4 % | 10.6 % | 12.3 % |
| Seen from far, by whole pixels, the frame in the middle | 9.58 | 0.54 | 2.52 |

With 64 places for each pixel, two pixels of a reference image differed by 3 of 255. With 256 none does.

## Consequences

- A map that moves by parts of a pixel, as with two fingers, still works its curves out in each frame. Fewer places
  would find them again, but they would move in jumps beside the boxes.
- Going through the points to know the box and the key is done for each shape in each frame.
- A shape may be worked out in several pieces while it is scrolled, and each piece takes a place among the ones that
  are remembered.
