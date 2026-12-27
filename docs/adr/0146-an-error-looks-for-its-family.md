# ADR 0146: an error looks for its family

Status: accepted

Closes: nothing.

## Decision

**A fixed error says which general check looks for others like it.** Its entry in `tests/bugs.zon` has
`.general`, with the name of a check that goes at random, and not of a test with its examples. When there can be
none, it has the reason. The verifier asks for it in every entry after the first 139, which were there before.

These are the new general checks. They run in `zig build ci`:

- **Growth.** `tests/growth` does the same with eight times the content and counts the instructions: each key and
  each use of the mouse in areas of twelve shapes of text, in texts that are only read, in lists and selects, and
  in SVG files with many of each thing. What touches what is seen may not cost more. What reads all of it may
  grow as the content does and no faster.
- **Controls against a model.** `tests/text_area` writes, selects with the mouse, copies, pastes, marks, undoes
  and is changed by the app at any moment, against a plain list of letters. `tests/controls` does the same with
  the select, the slider and the menus.
- **Hardly any room.** The four apps of `tests/whole_app` are used again by the same person with limits near what
  they took, or below. Until something is refused both show the same. After that the app goes on and rests.
- **One script for every system.** `src/platform/window_script.zig` opens, closes, hides and resizes three
  windows, with the focus, the mouse and a button. Each system says it in its own way, also late, and the app has
  to hear the same.
- **Drawings as others draw them.** `tests/svg_cases.zon` has 820 small SVG files, and how at least two of Firefox,
  resvg and librsvg draw each one. gpuzi has to draw the same, or be written there as refusing it.

## Why

Of 410 issues, some 70 were about time that grew with the content, 60 about texts and controls, 90 about one
system that did not do as the others, 85 about limits and several windows, and 25 about images and SVG. Each one
got its own test, and the next one was found again by a person, because its test only knew that one case.

Their first run found many errors that nobody had seen. The script found four, such as a window that closed
with a button held and left it held for the next one. The drawings found fourteen, such as a transform with a
mistake that made the whole file be refused. The others found five: an arrow in a long paragraph read all of it,
an accent after every letter made a line be read from its start, copying forgot the column of the cursor, a menu
that was opened again kept the deeper ones open, and an app drew for ever when a piece of a photo was larger
than what a frame may bring.

## Consequences

- `zig build check` stays about a minute. These checks take some minutes more of `zig build ci`.
- Where nobody counts instructions, `growth` compares nothing and says so. The verifier takes its names as
  something that another computer has to run, as it does with the tests of a Mac.
- The drawings are kept as numbers, so nobody needs those programs to run the check. Where the three do not agree
  there is no case.
- Some things do go through all of the content, and `growth` has a list of them with the reason. A new one in
  that list has to be worth it.
- Each model is written without looking at the code that it checks, and says which mistake it must notice in
  `tests/faults.zon`.
