# ADR 0020: keys, focus and actions

Status: accepted, 2026-12-19. Evidence: `src/core/shortcuts.zig` and the checks `compile_errors.unknown_action`
and `compile_errors.unknown_key`. The rest is decided here before building it, and closing phase 4 needs the
system `focus` of the simulator (K3).
Closes: nothing.

## Decision

1. **`platform` understands the keyboard.** With xkbcommon, a key arrives as three things at once: its place,
   the stroke that a shortcut compares, and the text that it writes, up to 16 bytes. Dead keys are over by
   then. Repetition is also made there, with the speed that the desktop says. So `core` gets the same events
   from a person, from a script and from a recording.
2. **A stroke ignores what only writes.** It has the small letter and the modifiers. With a layout that has
   no Latin letters, it has the one of the first layout that does, so `ctrl+c` works in Russian.
   Since #480 `src/platform/strokes.zig` decides it for every system. On Windows it is the name that the
   system gives to the key, and on a Mac what the key gives with command, also in a layout with Latin letters
   that has others then, as "Dvorak - QWERTY ⌘". A sign that the layout has itself is left, but with ctrl,
   alt or super a letter goes first: the "q" of Greek writes a semicolon.
3. **An action is a value of an enum of the app.** The list of shortcuts is read while compiling (T17). A
   text field has its own enum, and the two never mix.
4. **An element says which actions it answers**, with one handler for all of them. The action goes from the
   element with the focus outwards, to the first one that answers. What nobody answers is not an error.
5. **Shortcuts go first, text after.** If no shortcut answers, the text of the key goes to the `on_text` of the
   element with the focus. With `ctrl`, `alt` or `super` held, a key writes nothing.
6. **The focus is a view and a key**, not a place in the tree, so it survives a list that changes its order.
   An element that can have it needs a key.
7. **It is always something that the user can see.** It is resolved against the last presented frame, as a
   click is (A3). When that element goes away, the focus goes to the closest one around it that can have it,
   and if there is none, nobody has it. Tab then goes on from where it was, as in a browser, and does not start
   again from the first one. In what is modal somebody always has it, so there the next one gets it.
8. **Tab follows the order in which elements are described**, and a click gives the focus to what it meets.
9. **What an element says about keys is kept apart from its node**, in a list with its own limit, as texts
   are. Few elements need it, and nodes are near their limit of memory.

## Why not something else

- Handlers for each key in each element, as web pages have: nobody can list the shortcuts of an app or
  change them, and a mistake is found when somebody presses the key.
- The focus as a number of the node: the number is of another element after the list changes.
- Text as an event of its own: somebody would have to join it again with the key that wrote it, to know if
  a shortcut already used it.

## Consequences

- One app has up to 64 actions in each enum.
- A text longer than 16 bytes, which some files of dead keys can ask for, arrives in several events.
- xkbcommon asks for memory each time that the keyboard changes: one more written exception to "nothing is
  reserved after `init`".
- Input methods, for Chinese or Japanese, need more than this. They arrive in phase 5.
