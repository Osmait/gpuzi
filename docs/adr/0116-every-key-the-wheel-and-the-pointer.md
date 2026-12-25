# ADR 0116: every key, the wheel and the pointer that moves

Status: accepted, 2026-12-24. Evidence: `src/runtime/struck_test.zig`, the tests of `src/core/scroll.zig`,
`src/platform/font_finder.zig` and `src/platform/font_files.zig`, and `examples/guide/stage.zig`.

Closes: nothing.

## Decision

1. **`Keys.on_key`** hears each key that goes down, that is held and that goes up, while the focus is on the
   element or inside it. It only hears: shortcuts, writing and Tab go on as if nobody did.
2. **Who hears a key go down hears the rest of it**, wherever the focus goes meanwhile. When the window loses
   the focus, every key that is held goes up for the app.
3. **`Keys.on_wheel`** takes the wheel. What scrolls inside of the element goes first while it can move, and
   nothing around it does. `wheel_modifiers` says which keys have to be held, and then nothing scrolls at all.
   Without saying it, none may be held, so ctrl and the wheel still belong to a page around. Null is any.
4. **`Keys.on_move`** hears each move of the pointer over the element.
5. **`list_font_families`** gives the names of the families of the computer.
6. **A drag ends once**, with a release or with a `cancel`, which says where it was last. One that moved
   more than 4 units is no click of what is around it (#252, #256).
7. **What is held goes up** also when the inspector takes the keys, and when another app goes on with the
   same `Ui` (#188).

## Why

GPUI has all of these, and without them there is no game, no terminal that knows when a key goes up, no map
that is moved with the wheel and no chart with a line under the pointer.

- **Hearing and taking are not mixed.** An app that wants Tab or Escape for itself has shortcuts for that,
  which go first. A handler that also decided whether the key goes on would have to run before anything else
  is known, and the answer of one element would depend on another.
- **A key that never goes up is the usual mistake** of whoever writes this by hand: somebody walks for ever
  after a change of window. So it is not left to the app.
- **The wheel has one owner.** If the map moved and the page too, neither would be where the person wants it.
  The rule is that of what scrolls inside of what scrolls (ADR 0021): the closest one that can.
- **The place of a key comes with its letter.** W, A, S and D are next to each other only in some layouts.

## Consequences

- At most 16 keys are heard at once. The next one is not heard at all, neither down nor up.
- `Struck.symbol` is zero for a key that no shortcut could name, such as shift alone.
- The pointer that stays while the content moves under it is not told with `on_move`.
- How hard a touchpad of a Mac is pressed is not told. GPUI does, only there.
- A list of fonts is read again in each call, which takes some 10 ms. A family is still chosen at the start.
