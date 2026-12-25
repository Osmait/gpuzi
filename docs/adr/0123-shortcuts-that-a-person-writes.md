# ADR 0123: shortcuts that a person writes

Status: accepted, 2026-12-24. Evidence: `simulation.shortcuts.read_as_written`, and the tests of `core` and
`runtime`.

Closes: nothing.

## Decision

1. **`read_shortcuts` reads a text while the app runs**, with one shortcut in each line: "ctrl+k ctrl+s save".
   The app says where the text comes from.
2. **What is wrong is left out and told**: the first wrong line, its word and why. The other lines work.
3. **The usual shortcuts stay**, except the ones whose keys the text names. "ctrl+q -" leaves keys without an
   action.
4. **The list lives in the store**, in room of `Ui.Options.shortcuts_max`, which is 0 by default.
   `Context.set_shortcuts` copies it, and `Context.shortcuts` reads it.
5. **`Stroke.write` is the name of a key**, which `parse` reads as the same key.
6. **A key alone also takes away the usual ones of two keys that begin with it.** Whoever wrote it does not
   know them, and would wait one second each time (#246).
7. **A key alone that is left with `-` goes no further than the list of the app**: not to the controls, and
   not to Tab. It is `Action.nothing` there, it takes a place in the room, and a letter still writes (#245).
8. **After a blank, `//` ends the line** (#247).

## Why

- Lines and not JSON or ZON: a person writes them by hand, and one mistake must not lose the others.
- A line and not an error for all: the file is often read while somebody is in the middle of writing it.
- The list is copied because who asks has it in the stack or in a file that it closes.
- The names of the actions are those of the enum, so an app does not have to name them twice. An app that
  changes a name breaks the files of the people who use it, and they are told so.

## Consequences

- A shortcut has no context, as in GPUI "Editor && mode == full". Who answers an action is still what decides:
  the same keys may be for several actions in the list of the app, but not in a text.
- The keys of the controls go after those of the app, and can be given to others by it.