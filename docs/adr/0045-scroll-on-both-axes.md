# ADR 0045: scroll on both axes, with bars that are dragged

Status: accepted, 2026-12-21. Evidence: the checks of U13.
Closes: nothing.

## Decision

1. **`Scroll.axes` says which way the content moves: `.vertical`, `.horizontal` or `.both`.** Down is still
   what an element does when it says nothing, so no app changes.
2. **Each axis is a `Track` of its own**, with the same rules: how far it is, how much is seen, how much
   there is. The one that does not move has no content, so it never moves and has no bar.
3. **A wheel moves each axis on its own**, and each one looks for the closest element that can still go that
   way. A wheel with shift goes sideways when it only turns up and down, as in browsers and GTK.
4. **What asks to be seen is revealed on both axes**: the focus, the row of a list, the caret.
5. **The bar is dragged.** The button that goes down over it belongs to the bar until it is released: there
   is no click, no focus and no drag for what is under it. The content goes as far as the pointer took the
   bar since it was grabbed, so nothing is lost by going too far and coming back.
6. **The bar is 4 units thick and is grabbed from 8.** With two bars, the corner between them is of nobody.
7. **Rows of a list still go down only.** A list may move sideways too, with rows wider than it.

## Why

- Tables, code and long lines are wider than their place, and without this an app cannot show them.
- Shrinking the content or moving it by hand, as `text_field` does with its line, does not work for what
  has several elements inside.
- Two offsets in one element are simpler than one element inside another, one for each axis: the outer
  bar would leave with the content.

## Consequences

- A bar takes one hit area.
- A press on the track beside the bar goes to what is under it. The track is not painted, so nobody expects
  it to do anything.
- What is seen of a wide row is not cut to what fits: only rows are left out, never columns. A table with
  thousands of columns needs more than this.
