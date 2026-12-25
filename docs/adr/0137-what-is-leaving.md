# ADR 0137: what is leaving

Status: accepted, 2026-12-25. Evidence: `examples/guide/leaving.zig` with its tests, and the system `focus` of the
simulator with the faults `press_on_what_is_leaving` and `focus_stays_on_what_is_leaving`.

Closes: nothing.

## Decision

1. **An app keeps what is leaving and moves it itself**, with a `Transition` or a `Spring`, and takes it out when
   it is done. A page of the guide has the four steps.
2. **`Keys.is_leaving`** says that an element is only a picture from now on. Neither it nor what is inside it, also
   in other views, takes the pointer, the wheel, the keys or the focus, and a screen reader does not find it. A
   click goes to what is behind it.
3. **The focus goes to the closest one around it**, as when the element is gone. What was modal is not modal any
   more while it leaves.
4. **Who holds a key or a drag that began before hears its end.**

## Why

- gpuzi could keep the last picture of an element that is no longer described. But its letters, images and
  drawings are in places that are given to others as soon as nobody asks for them, so each one would have to be
  held for the picture too, with a limit and an answer for when there is no room.
- Such a picture cannot be laid out again. A row that closes, or a window that changes its size halfway, needs the
  element and not its picture.
- Keeping the views instead would mean that a view lives after its app destroyed it.
- Whether what leaves keeps its room is a question of the app. With its own height, it answers it.
- What an app could not do by itself was to stop the input of a whole part of the window. That is what the mark is.

## Consequences

- An app has to keep the data of a row until it is gone, and a timer to take it out.
- An app without room for one more timer leaves it closed and transparent until its next change.
