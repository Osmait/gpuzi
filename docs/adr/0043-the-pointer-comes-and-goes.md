# ADR 0043: an element may hear that the pointer comes and goes

Status: accepted, 2026-12-21. Evidence: the system `hover` of the simulator and the checks of U11.
Closes: nothing.

It goes on from ADR 0029, which left this for when something needed it.

## Decision

1. **`Keys.on_hover` hears that the pointer came over an element, and that it went away.** The handler
   gets a `Hovered`: a number that the app chose, and whether the pointer is there now.
2. **Only the closest element that asks is told**, from the one under the pointer outwards, as with the
   buttons. What is around it is told that the pointer went away.
3. **What the user sees decides (A3).** It is looked at again after each input and each frame shown, so
   something that moves under a still pointer hears it too. It is the same element while its view and its
   key are the same, wherever it goes.
4. **A press of any button counts as going away**, until the pointer comes over something else. So a
   tooltip that waits does not appear over the menu that the press opened.
5. **An element says which buttons it hears**, in `Keys.presses`. The others go on outwards, so a menu for
   the right button does not take the one that goes back.
6. **Each entry of a menu takes the focus, and the pointer gives it.** What is lit, what enter chooses and
   what a screen reader will say are one thing. The menu gives the focus back to who had it when it closes.

## Why

- The fill under the mouse stays as in ADR 0029: most elements only change color, and no view is described
  for it. A tooltip and a submenu do need to know, because time passes before they appear.
- A select keeps the focus and moves a mark of its own. A menu that opens over a field cannot do that: the
  field would take the arrows first.
- To tell every element around the pointer would show the tooltip of a row and the one of its button at the
  same time.

## Consequences

- An element that hears the pointer needs a key, and takes one of the places of `Limits.keys`.
- A menu has the limit of the popups of a window: four inside each other, counting a tooltip.
- A submenu that does not fit on the screen is slid by the compositor over the menu that opened it, not
  turned to the other side.
