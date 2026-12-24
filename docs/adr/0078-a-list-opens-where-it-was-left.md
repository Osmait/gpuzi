# ADR 0078: a list opens where it was left

Status: accepted, 2026-12-22. Evidence: the check `opens_where_it_was_left` of the system `rows` of the
simulator, with three faults, and `src/runtime/measure_test.zig`.
Closes: nothing.

## Decision

1. **`context.row_place(key)` says where a list is:** the number of the first row that is seen, how much of it
   is hidden above, and whether the end is seen. It works in both kinds of lists.
2. **`MeasuredRows.opens_at` takes that back.** The first frame of the list is already there. It counts only
   until the list is shown with rows, so an app may leave it there. A list that is empty until its messages arrive
   from a server opens there when they do.
3. **The place is a row and not a distance,** because in a list with rows of any height nobody knows the
   distance (ADR 0059). The row is counted from `numbered_from`, so older rows that come before do not move it.
4. **A list that stays at its end and was left there opens at its end,** also when there are more rows now.
5. **If that row is gone, the closest one is shown from its top.**

## Why

An app with several chats shows one at a time. A list that is not described keeps nothing, so each chat always
opened at its end. The port of a real app found it. The app keeps the place, and not the framework, because
only the app knows which lists come back and for how long.

A function that moves a list there after it is shown was the other way. The list would be seen somewhere else
for one frame, and the app would need to know when that frame was over.

## Consequences

- Right after a scroll and before the next frame, rows that nobody measured may be in sight. Then `hidden` is
  less than zero, from the first row that is known. It opens at the same place too.
- If the width is another one when it opens, the rows have other heights. The same row is at the top, but not
  the same line of it.
- A list with rows of one height has no `opens_at` yet: `row_place` tells where it is, and `reveal_row` goes to
  a row.
