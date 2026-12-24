# ADR 0115: letters with the stripes of a pixel

Status: accepted, 2026-12-24. Evidence: `golden.striped_letters` and the tests of `src/runtime/text_test.zig`.

Closes: nothing.

## Decision

1. **`App.Options.smoothing` is `.gray` or `.stripes`**, and it is `.gray` unless the app says so. An app that
   knows its screen, or that lets the person choose, says the other.
2. **A letter with stripes has three columns for each pixel in the atlas of letters**, and is a kind of shape
   of its own. There is no other atlas, and its name in the atlas says which of both it is.
3. **The shader says how much of each color is covered**, and the device mixes them one by one. It is another
   pipeline, from the same source, so an app with grays pays nothing for it.
4. **Where the device cannot do that, the three columns become one gray.** The first frame is painted before
   the device opens (ADR 0083), so nobody could ask before.
5. **A window that is not solid has grays**, and so has every window of a Mac, as in GPUI.

## Why

On a screen with few pixels letters are sharper this way, and GPUI has it on Linux.

GPUI has it always there. On a screen that is turned, or whose stripes stand in another order, letters get
colored edges, and Wayland often does not know the order. A person who sees that cannot tell what is wrong, so
grays stay as they were, and nothing that is drawn today changes.

## Consequences

- An app may be on two screens, and only one of them turned. Stripes are for the whole app, so it has to
  choose.
- FreeType is told to filter the colors. One that was built without that filter puts each color where its
  stripe is, which needs none.
- The atlas holds a third of the letters. The size of `AppLimits.glyphs` is enough for a page of code, and an
  app with many sizes can make it larger.
