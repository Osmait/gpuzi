# ADR 0093: the code for macOS is in main, and 1.0 still does not promise it

Status: accepted, 2026-12-23. Adds to ADR 0081. Evidence: `docs/macos/REPORT.md`, which says what was seen on a Mac
and what nobody tried.
Closes: nothing.

## Decision

1. **The port to macOS lives in main,** next to the code of Linux, and not in a branch of its own.
2. **1.0 is for Linux with Wayland,** as ADR 0081 says. macOS is there to be tried. No criterion of the plan is about
   it, and no phase waits for it.
3. **Each layer chooses its system in one file:** `src/platform/system.zig`, `src/gpu/system.zig` and
   `src/simulator/isolation.zig`. The rest names what those give, and does not know which system it is.
4. **`zig build ci` on Linux is what decides.** On a Mac three steps cannot pass yet, and `docs/macos/REPORT.md` says
   why. A change in a shared file is not refused because of a Mac, but what it breaks there is written down.
5. **`TextAction` has two values more,** `delete_start` and `delete_end`. On a Mac they are command and backspace, and
   control and k.

## Why

- Main changed the interface that a system has to offer four times in one day. Git joined them without a word, and
  the Mac would not have compiled. The longer the branch, the more there is of that.
- Two systems show what only fits one. The first check of both together found a picture that closed the app, and it
  did so on Linux too.
- Saying that macOS is supported would be a promise about things that nobody tried: a hand that drags a file, two
  screens, an Intel processor, a screen reader.

## Consequences

- Something new in `platform` or `gpu` needs its other half, or an answer that says that it is not there.
- Tests say `primary+c` and not `ctrl+c` when they mean the usual key.
- An app with a `switch` over every `TextAction` has two lines to add.
- macOS came before Windows, against the order of ADR 0081, because there was a Mac to try it on.
