# Where the port to macOS is

**Stage 1 is finished, 2026-12-23.** It stops here, until the owner says how to go on.

| Step of `PLAN.md` | State |
| --- | --- |
| 1. The build chooses by its target, and what is portable passes | Done |
| 2. The simulator on a Mac | Done, with 400 seeds |
| 3. Metal draws in memory | Done, the same pictures as Vulkan |
| 4. The window | Done. Pulling from its edge was not tried by hand |
| 5. The mouse, the wheel and the keys | Done with events made by a program. No person used it yet |
| 6. The example, the pictures and the report | Done |

## For who comes next

1. On Linux: `zig build ci` with this branch. It could not run whole here.
2. On the Mac: a person uses `zig build basket` with a trackpad, and pulls from its edges.
3. Decide about the table of the public API in `REPORT.md`.
4. If there is a stage 2, the order that would be noticed most: the keys to move by words, the clipboard, dead
   keys and input methods.

## Where to look

- `PLAN.md`: the files and what each one does.
- `DECISIONS.md`: what was decided, and why.
- `REPORT.md`: what works, what does not, and what each part would take.
