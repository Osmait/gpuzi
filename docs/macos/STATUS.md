# Where the port to macOS was on 2026-12-23

These are the notes of the port, as they were left when stage 4 ended. It is in `main` since then
([ADR 0093](../adr/0093-macos-is-in-main-and-not-in-1.0.md)), and [REPORT.md](REPORT.md) says what works.

| Step of `PLAN.md` | State |
| --- | --- |
| 1. The build chooses by its target, and what is portable passes | Done |
| 2. The simulator on a Mac | Done, with 400 seeds |
| 3. Metal draws in memory | Done, the same pictures as Vulkan |
| 4. The window | Done. Pulling from its edge was not tried by hand |
| 5. The mouse, the wheel and the keys | Done with events made by a program. No person used it yet |
| 6. The example, the pictures and the report | Done |

| Point of stage 2 | State |
| --- | --- |
| 1. The name in the fault tests of Linux | Done. It cannot be compiled on a Mac |
| 2. The keys that write | Done |
| 3. The clipboard | Done, on a pasteboard of the tests. Nobody pasted from another program yet |
| 4. Dead keys and input methods | Done. "´" and "a" were seen in a real window. No Japanese nor Chinese was tried |
| 5. The end of the session, and the diagonal pointers | Done. The session of the Mac was not closed to try it |

| Point of stage 3 | State |
| --- | --- |
| 1. What floats leaves the window | Done, and used by a program in a real window |
| 2. Dialogs, links, light or dark | Done. Two real dialogs were opened. No link was opened for real |
| 2. Notices | Done in stage 4 |
| 3. Dragging, in and out | Done with calls of a program. **Nobody dragged anything with a hand yet** |

| Point of stage 4 | State |
| --- | --- |
| 1. A bundle, signed only for this Mac | Done. It was opened, and the system knows it by its identifier |
| 2. Notices | Done with a center that the tests play. **No real one was seen**, because that asks for a permission |
| 3. Code that loads again | Done. `reload-check` passes whole, and a real window took other code |
| 4. The title bar of the app | Done, and used by a program in a real window. Nobody moved it with a hand yet |

## For who comes next

1. On Linux: `zig build ci` with stage 4, which touched `src/runtime/recording.zig`, `src/runtime/reload.zig`,
   `src/elements/title_bar.zig` and `src/stdx/window.zig`.
2. On the Mac: the list "To try by hand" in `REPORT.md`.
3. Decide about the table of the public API in `REPORT.md`.

## Where to look

- `PLAN.md`: the files and what each one does.
- `DECISIONS.md`: what was decided, and why.
- `REPORT.md`: what works, what does not, and what each part would take.
