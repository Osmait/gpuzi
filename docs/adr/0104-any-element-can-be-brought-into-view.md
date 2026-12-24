# ADR 0104: any element can be brought into view

Status: accepted, 2026-12-24. Evidence: the event `whole` of the system `scroll` of the simulator, with the
fault `element_brought_only_when_it_has_rows`, and a test in `src/core/scroll_test.zig`.
Closes: nothing.

## Decision

1. **`context.reveal(key)` brings the element with that key to where it can be seen,** in everything that
   scrolls around it, moving as little as possible. If it does not fit, its start is what counts.
2. **It always waits for the next layout.** What is brought is most often something that this same turn opened,
   and only the layout knows where it is and how tall.
3. **The element needs a key and nothing else.** It does not have to hear anything.
4. **It shares the eight wishes of `reveal_row`,** and they are fulfilled in order.

## Why

In the port of a real app, the form of a new session opens under the last project of the side bar, and there it is
below the edge: the button seemed to do nothing. The focus already brought its element, and a list its rows, but
an element that takes no focus had no way. GPUI has `ScrollHandle::scroll_to_item` for the children of what
scrolls. Here it is any element inside, at any depth, also through other views.

## Consequences

- It is seen in the second frame after the turn: the first one says where it is.
- A key that nobody has does nothing, as in `reveal_row`.
