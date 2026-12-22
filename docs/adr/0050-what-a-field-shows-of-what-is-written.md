# ADR 0050: the app says what looks different in a field, and hears where a menu was asked for

Status: accepted, 2026-12-21. Evidence: `notes.keyboard_only`, `notes.mouse_only`, `golden.notes` and the
tests of `area`, `menus` and `measure` in `runtime`.
Closes: nothing.

## Decision

1. **`TextArea.Options.parts_of` is a function from what is written to the parts that look different.** It
   gets the text and room for `parts_max` parts, and it is asked each time that the field is described. It
   sees nothing else, so the same text always looks the same.
2. **`insert` and `surround` are for the app.** `surround` puts a mark on both sides of what is selected, or
   takes it away when it is there, as one step of undo. They return an error when it does not fit.
3. **`ContextMenu.on_press` tells the app that a press opened the menu, and where**, before the menu shows.
   A menu that a key opened does not tell, because then the app already knows what it is about.
4. **`Context.scroll_of(key)` is how far an element of the view is scrolled**, as it was last painted.

## Why

- The editor of notes [G8.1] is the first app that needs them, and an app could not write them outside.
- A field that kept parts would have to move them with each letter, undo and paste. From the text alone
  they are never out of step with it, and what an editor of code needs is the same.
- A list cannot learn from hovering which row a right press was on: a press counts as the pointer going
  away, so that nothing stays lit under a menu. With the place and the scroll, the row is a division.

## Consequences

- The whole text is looked at again after each change. In the notes that is small next to shaping it.
- Shaping is of the whole field too. A letter in a note of 500 letters takes 0.6 ms with its frame, and in
  one of 67 KB 20 ms, which is late for a screen of 60 Hz. To shape only the paragraph that changed is
  work for phase 11 (ADR 0037).
- Parts that do not fit in `parts_max` look as the rest.
