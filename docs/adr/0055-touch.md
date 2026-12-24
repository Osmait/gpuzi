# ADR 0055: what a finger does

Status: accepted, 2026-12-21. Evidence: `test.runtime.touch` and the system `queue` of the simulator. It has
not been tried on a real screen: there was none.
Closes: nothing.

## Decision

1. **A finger is not a pointer.** The queue has four events of its own for it: it comes down, moves, goes up,
   or is taken away. Nothing is under the mouse because of a finger, so nothing stays lit where it was.
2. **It taps when it goes up where it came down, and scrolls when it moves** more than 8 units. What is under it
   goes with it.
3. **Over something that is dragged it takes hold at once**: a slider, a bar to scroll, the title bar and the
   edges of the window. There it does what the left button does.
4. **The app hears of one finger, the first one.** The others do nothing until it goes up.
   The mouse and a finger do not hold two things at once either: whoever came first keeps what it has, and
   the other one waits.
5. **A view does not know that there are fingers.** A tap runs `on_click`, and a drag runs `on_drag`.
6. **A finger that is down has its place in the queue to go up**, as a button does. When the queue loses
   something, it is taken away and does nothing.

## Why

- Sending a finger as if it were the mouse is what an app gets for free, and it is wrong: a list does not
  scroll, and a button stays lit after the finger is gone.
- What a finger means depends on what is under it, and only the frame knows that. So the platform says what
  happened, and `Finger` in `runtime` decides.
- Two fingers are for making a picture larger. No control of ours does that yet.

## Consequences

- There is no way yet to open a context menu with a finger. The usual one, to stay down for a while, needs a
  timer of its own.
- A list stops when the finger goes up. It does not go on by itself.
- A finger puts the caret in a text and scrolls it. It does not select.
- While the mouse holds something, a finger does nothing.
- The recordings have another version.
