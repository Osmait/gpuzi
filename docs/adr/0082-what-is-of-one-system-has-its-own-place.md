# ADR 0082: what is of one system has its own place in the interface

Status: accepted, 2026-12-22. Evidence: `docs/api.txt`, which `zig build api` compares, and every example, moved
to it.
Closes: V5.

## Decision

1. **`App.Options.linux` and `gpuzi.linux` have what only Linux has:** a bar of the desktop.
   `App.Options.vulkan` has what only Vulkan has: the validation layer, how many times it complained, and
   another driver.
2. **Raising a window is not an order that an app gives.** It needs a word of the desktop that no app gets,
   so the runtime does it by itself when a notice is pressed. It left `WindowCommand`.
3. **The other end of a channel is a `ChannelEnd`,** with `send`, `send_or_drop`, `receive` and `close`.
   Before, it was the number of a socket, and each app called the C library.
4. **`"primary+s"` is ctrl+s on Linux and Windows, and command+s on macOS.** Text fields use it to copy,
   paste, undo and select all. `"ctrl+s"` is still ctrl everywhere.
5. **Fonts that the system cannot find are `error.FontsUnavailable`,** and not the name of a library.
6. **The addresses of the buses are in `Sources.Options.linux`,** together, because only tests give them.
7. **A key in a test is `.any`** when it does not matter which one it is. Its number is what the system
   gives, and only says that two are the same.

They all come in one version, 0.2.0.

## Why

- An app for Linux must compile the same when gpuzi learns another system. What changes for that has to be
  known now, when there are three apps to change.
- A place with the name of the system says in the app itself that a line works only there.

## What was left as it was

- **`IconFinder`, `Notice`, the dialogs of files and `Paths`.** Another system can answer them, or say that it
  found nothing.
- **`app_id` and `DesktopOptions.id`.** Windows and macOS also have a name for each app.
- **`super`.** It is the key of Windows, and command on macOS.
- **The keys that move by words.** macOS uses another one for them, and that is decided with its port.

## Consequences

- An app that uses a bar, validation, a thread with a channel or `NoFontconfig` has to change.
  `docs/migrating.md` says how.
- An app for several systems asks `builtin.os.tag` before it uses `gpuzi.linux`.
- Nothing here was tried on another system. The port may still find something.
