# ADR 0075: the interface that apps see

Status: accepted, 2026-12-22. Evidence: `zig build api`, the compile errors of `tests/compile_errors.zig`, and
every example, moved to it.
Closes: nothing.

## Decision

1. **An app has a `Ui` with functions, and what it is made of is in `inner`.** `App`, `Builder`, `Pen`,
   `Timers`, `Reading` and `Context` keep their fields, which are not of the interface. `Context.entity` is the
   exception.
2. **A handler has the type of what it is given.** `HandlerOf(Typed)` names a function that takes a `Typed`,
   and `Handler` is one that has everything. `on` makes both, from what the function takes.
3. **`App.init` gets what it draws.** The number of windows and of shapes comes from the `Ui`, once.
4. **Three places for names:** `gpuzi` for an app, `gpuzi.testing` for its tests, and `gpuzi.low` for a window
   that draws its own shapes.
5. **`docs/api.txt` has all that an app can name**, with what each function takes and gives. `zig build api`
   fails when it changes, and when an app meets a type that has no public name. Ci runs it.
6. **What breaks goes in `docs/migrating.md`**, in one version for all of it: 0.1.0.

## Why

- Apps wrote `ui.store`, `ui.sources` and `ui.images`. Then nothing inside of the `Ui` could change without
  breaking them.
- Before, the field said nothing of what it gave. A function that took something else compiled, and was called
  with a number that meant another thing.
- The number of windows was written twice, and nothing said when the two were different.
- After 1.0 each of these would break the apps of other people. Today it breaks ours.

## What was left as it was

- `Style.wrap` and the names of `FrameLimits`, such as `nodes`. A message of the framework already uses them,
  and another name would not say more.
- One type for a window and for a part of the desktop, with `App.Options.layer`. Two would make the first app
  of everybody longer, for the few that make a bar.
- `Stays`, `DropKind` and the buttons of the mouse, which are clear where they are used.
- A theme in `Ui.Options`. It adds and does not break, so it can come later.

## Consequences

- Zig cannot hide a function that the rest of the framework uses. Those that are public only for it are in a
  list in `tests/api/api.zig`, and an app that uses them has no promise.
- A control that a function hears without its value needs `ignoring`, and a menu needs `by_number`.
  A function that was given its argument with `on_with` runs with that one, and not with the value.
- The maintenance app, the examples and the guide moved in the same change.
