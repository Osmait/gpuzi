# ADR 0153: an area says who hears the keys, and not where it is in the list

Status: accepted, 2026-12-29. Evidence: the systems `frame`, `hover` and `focus` of the simulator, and the numbers
below, measured in a chat app.
Closes: nothing.

It changes point 2 of ADR 0085, which left two of the three lists in their places.

## Decision

1. **A hit area names the closest element with keys by its place in the tree** (`HitArea.keyed_slot`), which does not
   change while the element lives. Before, it had its number in the list of stops of the same frame.
2. **Each frame that is seen has where in its list each of them is** (`Shot.stop_places`). It is written when the
   list is, and looked at only for the area under the pointer.
3. **The areas of a view that is taken may start in another place too.** `Place.shift` says how far for both lists.

## Why

ADR 0085 takes what did not change from the frame before, but only when its areas and its stops started in the same
place. One button more has one of each. In a list where the row under the mouse shows its buttons, that is each row
that the mouse goes by: everything after it was painted again, though nothing in it changed.

In that app, with the mouse over its side bar for 4 seconds, 52,564 of the 73,470 shapes that were painted were of
views that only had another place in the list of stops. While a chat scrolls, 16,432 of 206,438 were of views that
only had another place in the one of areas. The same program before and after, in turns, four rounds:

| | Cycles of the main thread | Instructions |
| --- | ---: | ---: |
| The mouse over the side bar | -10 % | -15 % |
| Scrolling a chat | -4 % | -2 % |

Another chat and writing did not change by more than the rounds differ.

## Consequences

- `Frame.stop_shown` gives the stop of an area that `area_at` found.
- The list of stops itself is still gathered again after the first one that comes or goes.
- Each frame that may be seen takes 4 B more for each element with keys that fits.
