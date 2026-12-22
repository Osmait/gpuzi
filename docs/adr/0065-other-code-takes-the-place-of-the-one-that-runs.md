# ADR 0065: other code takes the place of the one that runs, and nothing is unloaded

Status: accepted, 2026-12-22. Evidence: the checks of `tests/reload`, and S4 (ADR 0012).
Closes: nothing.

## Decision

1. **An app compiles its views a second time, as a library.** Its root has one line, `export_code`, with the
   same list of entities that the app gives to `Ui`. The program itself does not change: it starts with the
   code that it has inside, and takes the one of the library when it is written.
2. **`Ui.Options.reload` says where the library is.** A thread waits for that file and says it in a channel of
   the app, so it comes through the event queue like anything else. gpuzi does not run the compiler:
   `zig build --watch` does.
3. **Before anything is touched, both have to agree on their memory.** `stdx.shape_of` makes a number of a type
   while compiling: its fields, their places, and everything that its pointers lead to, with the version of
   Zig and its mode. One number is for what gpuzi shares, and one for each type of entity.
4. **If they do not agree, the old code goes on,** and a line says which type it is. The same for a type that
   is new, because its places are reserved when the app starts.
5. **If they agree, each type takes the functions of the library, and every view is described again.** Handlers
   are names (ADR 0012), so the ones that wait run the new code, and one that is gone runs nothing.
6. **No library is ever unloaded.** The state may point to words of the old one, such as the label of a button.
   Each one that is loaded is a copy in memory without a name, or the loader would give back the first one.
7. **Only a debug build does it.**

## Why

- Refusing is better than migrating. Who writes the app starts it again when the state changes, and the state
  that a wrong migration leaves is worse than none.
- S4 freed the old library because it only had numbers. An app has labels, tables and functions of its own.
- 12 MB for each time that the code is loaded is nothing in the afternoon of who writes an app.

## Consequences

- A function that the app keeps by its address, such as `parts_of` of a text area, runs the old code until who
  has it is created again. The same for the shortcuts, which are given to `Ui` when it starts.
- A number that keeps its type and changes its meaning cannot be noticed.
- An error has another number in each program. Nothing that is shared returns one: `Kind.describe` says true or
  false. A handler that calls `std.Io` of the app from the library may get an error with another name.
- `describe` that panics ends the app, as always.
