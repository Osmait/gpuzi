# ADR 0154: what is known already is written once, where it stays

Status: accepted, 2026-12-30. Evidence: the systems `frame`, `hover`, `focus` and `ink` of the simulator,
`tests/limits.zon`, and the numbers below, measured in a chat app.
Closes: nothing.

## Decision

1. **A letter that is in the atlas goes straight to the scene and to `KeptInk`** (`known_letter`), without an answer
   in between. Only one that has to be drawn, or that is not a letter, takes the way of before.
2. **The stops of a view that did not change may move in their list** (`Gathering.take_moved`), as its areas do since
   ADR 0153. Which one is around each of them moves with it. A view that shows others is still gone through.
3. **What an element said before is compared before it is written.** What few elements have is counted while a view is
   described, and not once more for each kind.
4. **An element that says nothing in `Paint` is painted without one**, and the others are read where they are.
5. **The area under the mouse is looked for when the mouse moves and when another frame is seen**, and not for each
   question of the same event.
6. **The desktop is told only what changed**: the size of the viewport, the places of the modifiers, and that a
   screen reader knows nothing, once.

## Why

Two profiles of that app said where the time went. The most expensive instruction of `Ui.paint` read an answer of 72
bytes in large pieces just after it had been written in small ones, which the processor cannot hand over until all of
them are in its cache. The stops were gathered again for each row that showed its buttons.

The same program before and after, in turns, five rounds. Cycles and instructions of the main thread:

| | Cycles | Instructions |
| --- | ---: | ---: |
| Scrolling a chat | -5.2 % | -9.8 % |
| The mouse over the side bar | -12.7 % | -8.1 % |
| Another chat | -3.5 % | -6.6 % |
| Writing | the same | -3.9 % |

The cycles of writing differ more between rounds than between both programs.

What was tried and left out, because it did not change more than the rounds differ: an atlas without its list of the
oldest letters, measuring the lines of a text in one pass, and presenting with `FIFO`. A cache of words needs places
where a text may be cut, and HarfBuzz gave none in a sentence with Inter.

## Consequences

- A painter for `KeptInk` has `known_letter` too. It may always answer `unknown`.
- `Frame.area_at` is quick for the place of the mouse and looks at every area for any other one.
