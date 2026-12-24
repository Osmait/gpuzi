# ADR 0095: who is late is asked again, and a GPU that does not end is lost

Status: accepted, 2026-12-23. Adds to ADR 0013. Evidence: the tests of `tests/faults` with a driver that is late at
each call where it may be.
Closes: nothing.

## Decision

1. **A window that gets no image within one second keeps what it shows, and the app goes on.** The next turn of
   the loop asks again, and from then on without waiting, until an image comes.
2. **Work of the GPU that does not end in time counts as a device that is lost.** The same for an image that the
   compositor gave back and whose last presentation does not end. The device is replaced, as in ADR 0013.
3. **`App.run` has no error for a wait that was too long.**

## Why

- A compositor that stopped for more than a second ended the app, and with it what
  somebody was writing.
- Asking again costs nothing: no image was taken, so nothing is left half done. To wait a second in each turn would
  leave the app deaf for as long as the compositor is.
- In the other two cases something is held that cannot be used or given back. Only the recovery gives it up, and
  after three in a row it says so with `error.DeviceLost`.

## Consequences

- An app whose compositor never gives an image again does not end by itself. It asks many times in a second, as it
  asks the GPU about its last frame, and hears its events.
- With two windows a device that is lost is still an error, also when it was only late.
- A `switch` that names one of the three errors that are gone does not compile. `docs/migrating.md` says it.
