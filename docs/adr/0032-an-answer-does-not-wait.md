# ADR 0032: an answer does not wait behind another frame

Status: accepted, 2026-12-20. Evidence: the system `queue` of the simulator, and `docs/BENCHMARKS.md` once S6 closes.
Closes: nothing.

This adds to ADR 0002, which still holds.

## Decision

1. **Who presses something sees the answer in the next refresh**, also when a frame without it is already
   waiting for that refresh. A key or a button that changes something draws a new frame at once, and it takes
   the place of the one that waits.
2. **Once for each refresh.** The frame that took the place of another waits for the screen like any other, so
   the app never draws more than twice what the screen shows.
3. **Only pressing counts.** Moving and scrolling go on, and the next frame has where they are by then.
4. **The app hears about each frame once**: the screen took it, it was lost, or it was replaced.
5. **The swapchain uses the mode `MAILBOX` where there is one**, with four images. With `FIFO` the new frame
   would wait behind the other, so there nothing is replaced and the pace is the one of before.

## Why

A click comes as three pieces of news: the mouse is over the button, the button went down, the button went up.
The first one already lights the button. When the last one arrived, that frame was waiting for the screen, and
the answer had to wait for the refresh after it: 5 ms of the 6 that a click on the side bar took at 144 Hz, and
up to 17 at 60.

Nothing is replaced while the queue has events, because one of them may say that the screen took the frame that
waits. Then the app would believe that nobody saw it.

## Consequences

- One more image for each window: 4 MiB of graphics memory at 1280x800.
- The frame callback still sets the pace. `MAILBOX` alone does not make the app draw more.
- Wayland answers about the frame that is replaced together with the one that replaces it, so the window forgets
  the first question.
