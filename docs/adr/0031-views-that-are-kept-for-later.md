# ADR 0031: views that are kept for later

Status: accepted, 2026-12-20. Evidence: the system `frame` of the simulator and `zig build measure-dashboard`.
Closes: nothing.

## Decision

1. **A view that nobody shows any more is kept**, with all the views inside it: its nodes, texts, shapes and
   sizes. If something shows it again, it goes back to its place and is not asked.
2. **Nobody can tell that it was kept**, except by the time that it takes. A frame with views that came back is
   the same as one made from nothing. The simulator compares both.
3. **It comes back at the same depth.** Inside something that is deeper or less deep it is made again.
4. **What is kept never takes the room of what is shown.** When something does not fit, the views that were
   kept first go first, and a frame is only refused if it would be refused without any of them.
5. **A change in a kept view waits.** It asks for no frame. The view is asked when it is shown again.
6. **Views with something that scrolls or that hears the keyboard are not kept**, nor the ones around them.
   Nor the ones with a caret. Where a list was and who has the focus would come back with them, and that
   breaks the second rule.

## Why

A page that comes back cost what it cost the first time, although nothing in it changed: 3,000 orders were
made again, text by text. In the app of gui-bench, without a window and in milliseconds (median):

| Step | Before | With this |
|---|---|---|
| To the page of messages and back to the orders | 59 and 35 | 0.12 and 0.22 |
| Hide all the orders with a search, or show them again | 25 | 1.6 |
| Hide one kind of order, or show it again | 6.6 | 1.1 |

- Keeping only the glyphs of the texts would be simpler, but they are about a third of the time.
- The app could hide a view instead of leaving it out. Then each app has to think about it, and what is hidden
  would count against the limits.

## Consequences

- The first time that a page is shown costs the same as before, 50 ms here. It is measured apart.
- An app that wants its pages to come back quickly gives room for them in its limits. With room for only one,
  everything works as before.
- A view may be asked less often than it is shown. That was never promised, and now it is written down.
