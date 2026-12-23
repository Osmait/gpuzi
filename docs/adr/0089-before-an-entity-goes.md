# ADR 0089: an entity may do something right before it is destroyed

Status: accepted, 2026-12-23. Adds to ADR 0005. Evidence: `src/runtime/menus_test.zig`.
Closes: nothing.

## Decision

1. A type of entity may have `before_destroy(*T, *Context(T)) void`. It runs once, right before the entity is
   destroyed, while everybody still finds it. There it destroys what only it knows of.
2. `MenuButton`, `ContextMenu` and `Tooltip` close there what they opened.
3. A `create` without room leaves a warning with the name of the type, whoever asked for it.
4. While a view describes itself nothing can be created, destroyed, leased, notified nor told anything. It ends
   the app, with a message that says so.

## Why

- `deinit` frees memory and has no context, so a control that was destroyed with its menu open left the menu
  alive for ever. There is room for few, and later ones did not open. Nobody was told.
- The alternative was an owner for each entity, `create_owned`, which destroys what is left. It needs one more
  word for each entity, and a rule for what is shown somewhere else. A function says the same in one line, and
  it also stops a timer.
- `describe` gets a constant context, but what it points at can be changed. A view that destroyed itself there
  was read after it was gone.

## Consequences

- It does not run for what is left when `ui.deinit` ends: then all of them go, in no order.
- An app that already had a function with this name and another shape does not compile, and the error says why.
