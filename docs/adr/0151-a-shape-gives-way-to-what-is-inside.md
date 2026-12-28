# ADR 0151: a shape gives way to what is inside

Status: accepted, 2026-12-28. Evidence: `src/layout/aspect_tests.zig`, whose numbers Chromium and Firefox agree
in, and the checks `aspect_kept` and `aspect_grows` of the simulator, with a fault for each part.
Closes: nothing.

It changes point 3 of ADR 0107, which said that a height that is `auto` follows the width, and nothing else.

## Decision

1. **The side that `Style.aspect` gives is no less than what is inside needs.** A height that follows a width is
   as tall as the content at that width. A width that follows a height is as wide as the content at its
   narrowest: the longest word of a text. It is the `auto` of `min_height` and of `min_width`, as in CSS.
2. **What is said counts, and not the content.** With a `min_height` in points or in percent, also zero, the
   height is the one of the shape and that minimum. `max_height` cuts it, also below the content. The same for
   the width.
3. **Only boxes and texts are inside.** An image, a drawing or a video has nothing inside, and neither has a leaf
   with a `content`, which is a size of its own. They keep the exact shape. The engine tells them from a text
   because `Leaves` knows only the sizes of the texts.
4. **What clips or scrolls keeps its shape too.** The style does not say it, so the core tells it to the layout
   when it packs the style.
5. **A row does not shrink a width that follows a height,** as a column did not shrink a height that follows a
   width: it would lose its shape. Who wants that says `min_width = .{ .points = 0 }`. What clips or scrolls is
   as before.

## Why

A card that is a square was as tall as its width says, also when its text needed more, and the text went over
what comes next. No style could avoid it. The comment of `min_height` said "no smaller than its content", and that
was not true here.

The browsers judged it. Of 1,107 random trees with some `aspect`, 595 were as in Chromium or in Firefox before, and
895 are now. The two do not agree with each other in 111 of them. In 2,536 other ones, 2,073 are.

## Consequences

- An app may see it: `docs/migrating.md` says how to have the shape of before.
- A height costs nothing more. What is inside was measured already, and the number was not used: a text is
  measured as often as in a box without an `aspect`. What is new is that a change inside goes on to the parent
  when it changes the height, as in any other box.
- A width that follows a height did not ask what is inside, and now it does, as any width that is `auto`. With 20
  boxes inside, the engine looks at 236 nodes the first time when the width is said and at 276 when the height is,
  the same with an `aspect` as without. When one of the 20 changes it looks at 99 and at 100, and without an
  `aspect` at 99 and at 158. A box without an `aspect` asks nothing new.
- These are not as in the browsers, on purpose:
  - A row with an `aspect` whose items stretch does not grow in Firefox, nor in Chromium when its parent is a row,
    although it does in a column. Here it always grows, because `stretch` is what every box has.
  - In a column, with a `max_width` in points, both cut the content to the height that this maximum would give. Here
    only `max_height` does.
  - What clips in a column that is too low shrinks to nothing there. Here it wants a minimum of zero (ADR 0011).
- And these because no width depends on what a height comes out to be (ADR 0011):
  - A box with an `aspect` and neither a width nor a height, which does not stretch, is as wide as its content in
    a column. In the browsers it is as wide as its height says.
  - A box that grows or shrinks along a column does not change its width.
