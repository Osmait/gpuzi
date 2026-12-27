# ADR 0066: going back in time is copying the state, and not doing everything again

Status: accepted, 2026-12-22. Evidence: the check `simulation.entities.goes_back` and `tests/inspector`.
Closes: nothing.

## Decision

1. **A moment is the state of every entity and the timers.** After each event that changed something it is
   copied, which needs nothing from the app because a state has no pointers (ADR 0005). When nothing changed
   there is no new moment.
2. **What an entity has in `data` goes back only if its type has `snapshot` and `restore`.** The fields of text
   have them. Without them the data stays as it is now, and the inspector says of which types.
3. **An entity that was destroyed keeps its data while some moment has it.** It is freed when that moment is
   forgotten. So it can live again, with the same handle. Meanwhile its place may be of another entity. Its
   `deinit` runs in its own place, because `data` may point into itself: whoever is there is put aside until it
   returns.
4. **`T` in the inspector stops the app and goes from moment to moment.** Escape comes back to now with nothing
   lost. Enter goes on from the moment that is seen, and what came after it is forgotten.
5. **While another moment is seen, the app hears nothing:** no keys, timers, messages or answers. The timers
   wait, and the rest is lost.
6. **A place never has the same handle twice,** also after going on from the past.
7. **It takes 4 MiB for the moments and 1 MiB for the data of the dead.** The oldest moment leaves when there is
   no more room. It is there when the inspector is. Then a new one is written apart first, in another 4 MiB, so
   that nobody leaves when nothing changed.

## Why

- Doing again everything that was recorded (ADR 0027) would also bring back what is in `data`. But the app
  would write its files again, send its messages again and delete again what it deleted.
- Copying is also right when the code is another one, which is what the tool is for: go back to before the
  failure, load the code that is right (ADR 0065), and go on.

## Consequences

- Where a list was and what had the focus are of the window and not of the app, and do not go back.
- The windows that were opened or closed stay as they are.
- What the app did outside, such as a file that it wrote, stays done.
- With the inspector `deinit` may run long after `destroy`. So what a thread writes in may not be inside of an
  entity, and what has to stop at once goes in `before_destroy` (ADR 0089).
- What undo knows of a field starts again when its text is another one.
