# ADR 0013: what happens to input that does not fit, and to a lost graphics device

Status: proposed, 2026-12-18. Evidence: the systems `queue` and `gpu` of the simulator, and
`tests/faults`.
Closes: nothing.

## Decision

1. The queue has a fixed size, 1,024 events by default, and never refuses an event. It merges, or it
   loses input and says so.
2. A turn of the loop handles at most 256 events. The rest waits, and the next turn starts with it at
   once. A frame is drawn at the end of any turn that needs one, also with events left.
3. Two pointer moves merge when nothing at all is between them. The last place and its time stay.
4. Of the size, the frame taken, the close request and the reset, at most one waits. A new size takes
   the place of the old one. Each of the four always has room.
5. A press is accepted only if its release fits too. So a release always fits.
6. Input that does not fit is replaced by a `reset`. Until the app hears it, all input is lost and
   counted in it. Afterwards nothing is held, and it says where the pointer is and whether the window
   has the focus.
7. The queue is the only place that judges the outside. What makes no sense is dropped there.
8. A lost device or surface is replaced completely, from the Vulkan instance to the buffers. The app
   only sees that it has to draw again.
9. After three recoveries without one finished frame, the loss is returned as an error.

## Why

- Merging across a button or a key changes the order, and then a click lands where the pointer was
  not. Across the wheel it would scroll something else.
- Losing one event in silence is the worst choice: a lost release leaves a key down forever. A reset
  is simple to understand and to record.
- The reset carries the truth because a focus or a pointer that left may be among what was lost.
- After a reset the releases of the keys that are still down mean nothing, and are dropped.
- Leaving the window, losing the focus and a reset end what was held without a release, because a
  release is a click. Capture is a held button, so it ends too.
- Repairing only part of the device needs a path of its own for each part. Doing all of it uses the
  code that opens a window, which is tested with every call failing.
- A device can accept a frame and die on it, again and again. So only a finished frame proves that it
  works, and not one that was accepted.

## What counts as nonsense

| What arrives | What the app gets |
| --- | --- |
| A place that is not a number, or infinite | Nothing |
| A place beyond 8,388,608 units, the most that Wayland can say | The limit |
| A size above 16,384 pixels, or a scale above 32 | The limit |
| A scale of zero | Nothing. The last good one stays |
| A size of zero | The size, and no frames |
| An unknown button or key | Nothing |
| A second press, or a release without a press | Nothing |
| A move, a button or the wheel with the pointer outside, or a key without the focus | Nothing |
| A time before the last one | The last one |
| A frame taken that nobody asked for | Nothing |
| Anything after the close request | Nothing |

## Consequences

- The app may trust the order: the pointer enters before it moves, and the focus comes before a key.
  A script for the headless window has to say both.
- There is no composition yet. What it needs to remember belongs in `InputState`, whose reset starts
  from nothing.
- A loss while the app opens is an error of `init`: there is nothing to recover yet.
- If creating things again fails for another reason, such as memory, that error reaches the caller.
- A recovery blocks the main thread for as long as opening a device takes. It was not measured.
- A still app asks the GPU about its last frame until it is finished, and then sleeps.
- When the queue still holds a newer size, Wayland stretches one frame to it.
- All of this was tested with a fake driver. No real device was lost.
