# ADR 0012: handlers have a name, and entities live in one store

Status: proposed, 2026-12-18. Evidence: `s4_hot_reload` in the `phase-0` branch, and the simulation
`entities`.
Closes: S4, D7.

## Decision

1. A `Handler` is a function, an entity and an argument of 64 bits. The function is a hash of 64 bits of
   its type, its name and the type of its argument. It is never an address or a position in a table.
2. Each type of entity has a table of its functions, made while compiling. The function is looked up there
   on every click. All builds do the same: there is no faster way only for normal builds.
3. Whoever writes the app names a function as `context.on(.increment)`. The compiler checks that it
   exists, its shape, and the type of the argument.
4. A handler whose entity is gone, or whose function is not in the code, is dropped and counted.
5. An entity is a struct with `state` and, if it has memory of its own, `data` and `deinit`. With
   `describe` it is also a view. Other fields do not compile.
6. Each type reserves its places at the start. An entity does not move while it lives. A handle tells its
   type by its index.
7. Changing an entity needs a lease. A second lease of the same one ends the program. Destroying a leased
   entity hides it at once and frees it when the lease ends, so a dialog can close itself.
8. `describe` gets a constant context, which cannot change anything.

## Why

The rule for S4 was fixed before running it: after a reload the stored handler runs the new code, never
another function, and what no longer exists is noticed.

| What the node keeps | What happened |
| --- | --- |
| An address, freeing the old library | A crash, or another function when the new library lands in the same place |
| An address, never freeing | The old code runs, and nobody sees the change |
| A position in a table | Adding or removing a function makes it run another one |
| A hash of the name | A changed argument is read as something else |
| A hash of the name and the type of the argument | Passes every case that can be detected |

Looking up the name among 64 functions took 18 to 45 ns on a busy machine, against 1 or 2 ns through an
address. It happens once per click. A handler has 24 bytes in both cases.

## Consequences

- After loading other code every view has to be marked before any input is handled. A number that keeps
  its type and changes its meaning cannot be detected in any other way.
- The table of a library, with the names in it, has to be replaced before freeing that library.
- Renaming a type, its file or a function makes another name. Recordings from before the change will drop
  those handlers.
- An app lists its types of entity with their limits, also those that come from a library of widgets.
- A function that cannot do its work has nobody to give the error to. It has to show it in its state.

## Not decided here

- How a view finds out that an entity it reads has changed. Today who changes it notifies the view.
- Refusing a library whose state has another layout, and migrating the state. The experiment did the
  first. Both belong to phase 7.
- The store of short texts of ADR 0005, which needs the text of phase 3.
