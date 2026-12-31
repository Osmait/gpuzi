# ADR 0156: a drawing has boxes that are no outlines

Status: accepted, 2026-12-30. Evidence: two tests of `src/scene/drawing.zig`, one of `src/runtime/drawings_test.zig`,
the systems `frame` and `strips` of the simulator, the misuse check, and the numbers below.
Closes: nothing.

## Decision

1. **`Pen.box` paints a box of one color**, with round corners or without them, over what the drawing has before it.
   It goes to the graphics card as the box of an element does: nothing of it is worked out by the processor, kept or
   sent as pixels.
2. **Boxes that follow each other travel together**, six words each, after one head that says how many they are.
3. **Their edges go to whole pixels**, as those of an element. The same boxes as elements give the same picture, byte
   by byte.
4. **They have no border, gradient or turn.** An element or an outline has them.

## Why

A heat map of 14,400 tiles that take another color in each frame was one of the two apps, out of twelve pairs, where
gpuzi was slower than GPUI, which paints them in a `canvas`. gpuzi needed an element for each tile: its style, its
place, who it answers to. With one it also went over the limit of `hit_areas`, and its window was empty.

`Pen.rectangle` already existed, but it is an outline: each one of another size is worked out and kept, and there is
room for 1,024 of them.

Three rounds in turns, medians. The time is what the main thread takes for a frame:

| | An element each | `Pen.box` | GPUI, `canvas` | GPUI, a `div` each |
| --- | ---: | ---: | ---: | ---: |
| The frame in the middle, ms | 3.07 | 0.68 | 2.24 | 15.59 |
| The slowest 1 %, ms | 3.61 | 0.81 | 2.59 | 18.47 |
| Processor | 19.5 % | 4.4 % | 14.1 % | 96.6 % |
| Memory, MB | 121 | 104 | 139 | 197 |

## Consequences

- Nobody can point at one of them, and a screen reader hears only what the element of the drawing says.
- An app with more than about 10,000 raises `limits.drawing_words`.
- `Shapes.next` gives either a shape or boxes, for who walks a drawing inside of gpuzi.
