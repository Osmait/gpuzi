# ADR 0059: lists that measure their rows, and keep nothing of the others

Status: accepted, 2026-12-22. Evidence: the system `rows` of the simulator and `src/core/scroll_test.zig`.
Closes: nothing.

## Decision

1. **`builder.open_measured_rows` opens a list whose rows are as tall as what they have.** The app says how
   many there are and how tall the lowest one may be. A lower one is made that tall.
2. **Only the rows that are described are measured, and nothing is kept of the rest.** There is no table of
   heights, so a list of ten million rows takes the same memory as one of ten.
3. **A list holds on to a row that is seen, not to a distance from its first row,** which nobody knows. It is
   the first row with its top in sight. When what is above it changes, it stays where it is.
4. **The lowest height makes the first try enough.** The rows that are described cover what is seen even if
   all of them are that low, so a list is not shown with a hole while it learns how tall its rows are. While
   only the place changed since the last layout, the rows that are here count as tall as they are, and just the
   ones that come are taken for the lowest (added 2026-12-31).
5. **Further than one window from the rows that are here, a jump is a guess,** by the mean of the rows that
   were seen. Nobody can tell, because those rows were never on the screen. Nearer than that it is exact.
6. **The bar goes by rows and not by distance.** Of the rows that are not seen, it tells which part is before.
   So it is at its start and at its end when the list is, and it stays under the pointer that drags it.
7. **`numbered_from` says the number of the first row.** An app that puts 50 rows before the others takes 50
   away from it, and what is seen does not move. An app that forgets its oldest rows adds to it.
8. **`stays = .at_its_end` is for a chat or a log:** it opens at its end and goes on there while it grows,
   until somebody scrolls away.
9. **A row that is asked for in the turn that changes the rows is one of the new ones** (added 2026-12-24). It
   is worked out while the list is described, which is when its number is known.

## Why not something else

- A table with the height of each row, as other libraries have: the bar would go by distance. It costs memory
  for each row, a limit of rows or memory that grows, and work to put rows in the middle of it.
- Asking the app for each height before the layout: it does not know how many lines a text takes.
- Following a row by its key when others come before it: it would be automatic, but only for the few rows that
  are described, and a list that is sorted again would move by itself.

## Consequences

- The bar may move at another speed than the content where rows are much taller than the others.
- The size of the thumb changes a little while the first rows are seen, because it follows the mean.
- `context.scroll_of` says nothing of these lists. `context.row_place` does (ADR 0078). `on_hover` and `on_click` of a row say which one it is.
- A row that is so tall that nothing else is seen keeps its top while it grows, as a message that is being
  written. If it shrinks to less than what is seen, the same part of it is shown.
- The rows go one below the other. A list to the sides with columns of any width would need the same again.
