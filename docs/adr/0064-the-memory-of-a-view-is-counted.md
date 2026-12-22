# ADR 0064: the memory of a view is what it takes of each limit, counted when somebody asks

Status: accepted, 2026-12-22. Evidence: the check `simulation.frame.memory_of_each_view` and `tests/inspector`.
Closes: nothing.

## Decision

1. **A view takes places of the limits,** and that is what is said of it: elements, texts, letters, shapes and
   so on, with the names that an app writes in `Limits`. The bytes are those places by the size of each one.
2. **It is counted by going through its elements** when somebody asks. Nothing is added to what a view has, and
   an app that does not ask pays nothing.
3. **What is inside of another view belongs to that view.** So the sum of all of them is exactly what is in use,
   and the simulator checks it after each frame.
4. **The views that are kept and not seen are counted too,** and said apart (ADR 0031).
5. **`M` in the inspector shows it:** each limit with how full it is, the fullest first, and the views that take
   most. A click on one goes to it, and to the line that made it.

## Why

- Everything is reserved when the app starts. A view never makes the process larger, so its bytes alone answer
  no question. What stops an app is a limit that fills up, and who fills it.
- Counters in each view would have to be right in every path that changes one. This cannot be out of date.

## Consequences

- The memory of an entity itself, `state` and `data`, is of its type and of the app, and is not here.
- The pictures and the letters in the graphics card are shared by every view, and are not divided among them.
- It takes a walk over the whole window each time that the panel is painted.
