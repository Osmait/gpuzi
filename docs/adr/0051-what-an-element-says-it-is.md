# ADR 0051: what an element is, is asked for only when somebody listens

Status: accepted, 2026-12-21. Evidence: `reading_is_what_is_shown` in the simulator and the tests of
`reading` in `runtime`.
Closes: nothing.

## Decision

1. **A view says what its elements are with `Builder.say`**, right after `open` or `leaf`: a role, a name,
   states, a value and the place of a row. Without a screen reader it returns at once and nothing is kept.
2. **`Ui.read` describes every open view again** into the memory where views are described, which is free
   between frames, and pairs each node of the tree with its description. The result lasts until the next
   frame is prepared. While something is about to change there is none.
3. **What nobody says is guessed from what it does.** A text is a label, what is clicked a button, what is
   written in a field, and a box is not told at all. What is inside of it is, as if the box were not there.
4. **The name of a button is the texts inside of it.** A control inside of a row is a thing by itself, and
   so is what floats from it, such as its menu.
5. **What does not fit is left out of the reading**, which says so in `is_whole`. No frame is refused by it.

## Why

- `Node` and what is described are full at 384 bytes each, and the tree keeps glyphs and not letters. A
  store of roles and names would need both again, for a listener that most windows never have.
- The description is where the names already are. To ask for it again cannot disagree with what is seen,
  because only a window with nothing marked is read, and the simulator checks it against its model.
- With roles guessed from what elements do, an app that never thought of this is still usable.

## Consequences

- `describe` runs also when nothing changed. It has to say the same for the same state, as it already did.
- The first question after a frame costs what it costs to describe the window, and the others only a walk.
  That lasts until the next frame, or until any code of the app runs, because what is described may point
  into what it changes.
- An icon alone has no text, so its button needs a name. The slider, the select, the progress bar and the
  fields got one that can be given.
