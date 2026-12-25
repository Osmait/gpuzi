# ADR 0114: VoiceOver, and more to say

Status: accepted, 2026-12-24. Evidence: `accessibility.gallery`, the tests of `src/runtime/voice_over_test.zig`
on a Mac, and `examples/guide/heard.zig`.

Closes: nothing.

## Decision

1. **A Mac is answered from the same `Reading`** as AT-SPI (ADR 0054). There is an object of `NSAccessibility`
   for each thing that was asked for, and it keeps only which one it is.
2. **There is room for an object of each node of each window**, so none takes the place of another one that is
   there. Those whose thing is gone answer nothing. The room is reserved with the app, 28 bytes for each node, and
   nobody writes in it before a reader asks. There were at most 1,024 before, and in a window with more texts than
   that the reader got elements that said nothing.
3. **While nobody asks nothing is made**, and nothing is told.
4. **What a reader does goes through the event queue**, as on Linux, so a recording has it.
5. **`Access` says more**: a description, the keys, an id, a level, a place in a table, an orientation, and the
   step and the words of a value. There are roles for tables, trees, numbers, alerts and how things are.
6. **`Value.on_set` puts a value from outside.** A reader of a Mac has no arrows for a slider: it says "more"
   and "less".
7. **An alert is told when its text changes**, wherever the focus is. What a window shows when it opens is not
   news.

## Why

GPUI has these words and speaks with VoiceOver. An app that a person cannot hear is not finished, and on a Mac
nobody could hear one made with gpuzi.

The objects do not keep what they say, because a second tree has to be kept equal to the first one.

## Consequences

- A `Ui` that nobody may read, with `sources.voice` null, says nothing on a Mac either.
- A Mac has no place for the keys of a thing, so they are said after its description.
- The interfaces of AT-SPI for tables are not there. The places are attributes, which is where Orca looks for
  those of the web.
- Orca and VoiceOver have to be heard by a person before 1.0 (G9.1). The tests ask what they ask, and hear
  nothing.
