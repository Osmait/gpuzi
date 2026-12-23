# ADR 0094: a popup never waits for the compositor

Status: accepted, 2026-12-23. Changes the images of ADR 0038. Evidence: the simulation `popup`, and the tests of
`tests/faults` with a driver that counts each time that it would wait.
Closes: nothing.

## Decision

1. **A popup presents with `MAILBOX`,** as its window does since ADR 0032, and with four images.
2. **Where the driver only has `FIFO` there are no popups.** What floats is drawn inside of the window, as when the
   compositor closes a popup by itself.

## Why

- With `FIFO` the driver waits inside of `vkQueuePresentKHR` until the compositor answered the last image. It waits
  without a limit, in the thread of the app.
- A compositor does not answer for a surface that nobody sees. A menu that closes just after a frame, or a popup out
  of the screen, left the app frozen for ever.
- The window already sets the pace, so nothing is drawn more often than before.
- To pace each popup by its own answers was the other way for `FIFO`. A popup that closed still waits for an old
  answer, so its images would have to be made again each time, for drivers that nobody has shown us.

## Consequences

- With such a driver a menu is cut at the edge of its window. In a bar, almost all of it is.
- A popup takes the memory of one image more.
