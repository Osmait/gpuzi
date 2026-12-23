# ADR 0080: texts that are only read are selected too

Status: accepted, 2026-12-22. Evidence: `src/elements/text_selection.zig` and `examples/guide/selecting.zig`,
which `zig build check-guide` uses without a screen.
Closes: nothing.

## Decision

1. **`Pointed` has a tag,** which the app gives with `context.on_point(.name, tag)`, as `Hovered` has. One
   function hears all the texts of a conversation, and knows which one was pressed.
2. **`TextSelection` is a value that the app keeps in its state.** It turns what `on_point` hears into a part of
   one text, gives the marks to paint it and the bytes to copy.
3. **It is not an entity,** and nothing is selected unless the app says so. A conversation has hundreds of
   texts and only one selection.
4. **It asks for the bytes each time.** It keeps only places, so a message that grows while it is written keeps
   what was selected, and one that shrank never gives half a letter.
5. **What finds letters and words is one code,** for what is written and for what is read
   (`src/elements/places.zig`).

## Why

The port of a real app could not select the text of a message: `on_point` did not say which text it was.

The runtime could do all of it by itself, as a browser does. Then it would need to know which texts may be
selected, where the order of them is, what `ctrl+c` means when something else has the focus, and to keep the
bytes of what is no longer described. An app says those things in a few lines.

## Consequences

- What is selected does not go from one text to the next one.
- The tag has 28 bits, which is what is left in the 64 of a handler. `Pointed.What` has 3 bits for it.
- Each text that is selected takes one of `limits.keys`, and `ctrl+c` needs something with the focus.
