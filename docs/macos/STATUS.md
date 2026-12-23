# Where the port to macOS is

**Stages 1 and 2 are finished, 2026-12-23.** It stops here, until the owner says how to go on.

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

## For who comes next

1. On Linux: `zig build ci` with this branch.
2. On the Mac: the list "To try by hand" in `REPORT.md`.
3. Decide about the table of the public API in `REPORT.md`.

## Where to look

- `PLAN.md`: the files and what each one does.
- `DECISIONS.md`: what was decided, and why.
- `REPORT.md`: what works, what does not, and what each part would take.
