# ADR 0057: dragging between programs

Status: accepted, 2026-12-21. Evidence: `drag_and_drop.apps`, `test.runtime.drop`, the system `queue` of the
simulator, `tests/faults/typing.zig`, and files that went to a GTK program and came from it in Hyprland.
Closes: nothing.

## Decision

1. **An element says what it takes**: `on_drop`, and `drops` for files or a text. The closest one to the pointer
   that takes what is offered gets it, and `on_drop_over` tells it when to light up.
2. **The other program is told only when that changes.** So it shows whether it can be let go there.
3. **Files arrive as paths of this computer.** A link to anything else is left out, and if none is left, nothing
   was let go.
4. **Dragging out starts in the app**: `on_drag_out` runs when the button is pulled more than a few units, and
   there the app calls `start_drag`. From then on it is no click.
5. **It is always a copy.** We neither offer to move something nor accept it as moved.
6. **What was let go is never replaced in the queue** by something that comes over the window later. Until the
   app has heard it, nothing else is read, because its bytes are in the only room there is.
7. **There are two rooms, one for what comes and one for what goes**, of `drop_bytes_max` each: 64 KiB unless
   the app says otherwise. What does not fit is refused whole.

## Why

- What is under the pointer depends on the frame that the user sees, and only `runtime` has it. The platform says
  where it is and what it is; the frame says who takes it.
- To move a file, one of the two programs has to delete it, and a mistake there loses it. A copy never does.
- The bytes of the other program are not trusted: they are read like a paste, without waiting, with a limit and an
  end.

## Consequences

- There is no picture of what is dragged under the pointer: the compositor shows its own. Ours would need a
  surface of its own.
- Something that is dragged inside an app goes through the compositor too, as if it were another program.
- Something else that is dragged while the last one is still being read is refused.
- A list does not scroll by itself when something is held over its edge.
- A finger can let something go in a window, but it does not drag anything out of it.
- A recording leaves out what is dragged, as it does with a paste.
