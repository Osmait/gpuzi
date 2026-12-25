# ADR 0109: keys in order, groups under the mouse, and two fingers

Status: accepted, 2026-12-24. Evidence: the systems `focus` and `queue` of the simulator, with the faults
`group_left_before_its_end`, `pinch_of_no_size` and `caps_lock_kept_without_focus`; tests in
`src/runtime/chord_test.zig`, `src/runtime/pinch_test.zig`, `src/runtime/menus_test.zig` and
`src/core/texts_test.zig`.
Closes: nothing.

## Decision

1. **`Keys.tab_index`, `skips_tab` and `groups_tabs`** say in which order Tab goes. The numbers inside of a
   group only count there.
2. **A shortcut may have two keys**, "ctrl+k ctrl+s". The first one waits one second for the second one. If
   that one does not come, or is another, the first one does what it does alone.
3. **`Paint.is_group` and `follows_group`** make what is inside of a box look as if the mouse were over it
   while the mouse is anywhere over the box.
4. **`Tooltip.data.stays`** lets the pointer go to what a tooltip shows, and `view` shows any view in it.
5. **`Keys.on_pinch`** gets two fingers that open or close over a touchpad. Each step says how much larger than
   the step before it is.
6. **`Ui.hear_modifiers`** and **`Context.has_caps_lock`** tell what is held when nobody pressed anything else.
7. **A letter that waits is written when the wait is forgotten**, in the window where it was pressed, and
   before what an input method writes (#187).

## Why

GPUI has all of these, and an app could not make the first three by itself without describing all of its
views again each time that the mouse moves.

- **A chord is of the app only.** The shortcuts of the fields and of the menus have one key, so nothing that a
  person writes waits, unless the app gave that letter to a chord and somebody around the focus answers it.
- **A press of the mouse forgets the first key**, and so does losing the window. A shortcut that runs a second
  after somebody went on with something else would be a surprise.
- **A group stays in its view**, as colors do. What a view shows does not depend on where another one puts it.
- **A step and not a total.** Wayland counts from the start of the gesture and a Mac from the step before.
  Who multiplies steps needs no memory of when it began, and a lost event only loses its step.

## Consequences

- A compositor without `zwp_pointer_gestures_v1` tells of no pinch. Nothing else changes there.
- A step is never more than 64 times larger or smaller, and one that is no number is dropped.
- Recordings of older versions are not read, because a reset now says whether the capitals are on.
- Turning with two fingers is not told. Wayland says it and GPUI does not.
