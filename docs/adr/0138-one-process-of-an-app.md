# ADR 0138: one process of an app

Status: accepted, 2026-12-25. Evidence: `portals.instances`, with a bus of its own and two processes that start at
the same time, the tests `instance` of `platform`, and `examples/guide/once.zig`.

Closes: nothing.

## Decision

1. **`Ui.give_to_first(arguments)`**, before `App.init`, is all that an app says. True when another process of it was
   there before: that one has the links and the files now, and this one ends. An app that does not call it may run
   as many times as before.
2. **What is given arrives as links on every system**, with `Ui.hear_links`, also the arguments of the first
   process. A path is made whole with the folder where the program was started, and written as `file://`.
3. **On Linux the first process has the `id` of the app as its name on the bus of the session**, and answers
   `Open` and `Activate` of `org.freedesktop.Application`. The one that starts later calls them, with the word that
   the desktop gave it to bring a window to the front (`XDG_ACTIVATION_TOKEN`).
4. **A window is always seen.** Without a bus, with an `id` that is no name for it, or when nobody answers in two
   seconds, this process goes on by itself.
5. **A Mac starts an app only once by itself.** There the call only keeps the arguments.

## Why

- The bus knows when a process ends, however it does. A file with a number, or a socket in a folder, stays behind.
- The interface is the one that desktops and other toolkits use, so a desktop can call it too.
- It waits before the window opens because a process that will end should not show one. Two seconds are for an app
  that is busy. One that takes longer opens the links twice, which is better than nowhere.
- It is a call and not an option, because its answer is that the program ends, which only its `main` can do.

## Consequences

- Any program of the same person can call `Open`. A link that arrives is as little to be trusted as one of a page,
  which was so already.
- `ActivateAction` is refused: gpuzi says no actions in the `.desktop` file yet.
