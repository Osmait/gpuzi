# ADR 0073: the pipeline is made while the first view is drawn

Status: accepted, 2026-12-22. Evidence: 40 starts of the app of S6, ten in each of four ways, in turns.
Closes: nothing.

## Decision

1. **A window makes its pipeline in a thread of its own.** The app describes and draws its first view
   meanwhile, and the first frame waits only if the pipeline is not made yet.
2. **The thread ends with that frame.** After it an app has the same threads as before.
3. **One at a time.** If another window opens while the maker is busy, that window makes its own pipeline
   and waits, as before. So does an app that cannot have one more thread.
4. **A failure to make it arrives with the first frame** and no longer from `App.init`. Running the app
   again tries once more.
5. **`in_threads = false` does the same work in one thread, as late as it can be done.** The tests that make
   each call fail need the calls in the same order each time.

## Why

- The start of the app of S6 is mostly the driver. In the best of 14 starts, 235 ms to the first frame, the
  instance took 74 ms, the device 50 and the objects of the window 45, almost all of that for the pipeline.
  Our own work was 34 ms for the first view and 16 for the fonts and the views. All of it was done in a row.
- The first view needs nothing from the pipeline. With both at once the best start went from 322 to 284 ms,
  and the median from 368 to 305.
- These times are from a busy computer, so they say how the parts compare and not how long a start takes.
  The official time comes from gui-bench.
- **The official time is almost the same:** 210 ms, and 213 before. On a quiet computer the thread saves about
  4 ms. It stays, because it helps when the computer is busy.

## What did not help

- **A cache of shaders kept between starts,** or none at all: the driver took the same 52 to 56 ms.
- **Only the driver of the GPU,** without the one in software that the loader opens too: no difference.
- **Making the instance in a thread before the fonts are read:** 13 ms less in the median, on top of the
  rest. It needs a call that every app has to know about, so it waits for the review of the API.

## Consequences

- The golden images of whole windows, and the check of two frames in flight, make their pipeline in a thread
  too, with the validation layer listening.
- `App.init` may work with a driver that cannot make our pipeline. Then `App.run` gives the error.
