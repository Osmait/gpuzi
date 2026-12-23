# ADR 0083: the device opens while the first view is drawn

Status: accepted, 2026-12-22. Evidence: starts of the app of S6 in turns with the version before and with
zui, on a busy computer.
Closes: nothing.

## Decision

1. **`App.init` opens the window and a thread opens the GPU.** The app describes and draws its first view
   meanwhile. The thread ends before that frame is sent.
2. **The glyphs of the first frame wait in memory of our own,** and are copied to the one of the device when
   there is one. Later frames write there directly, as before.
3. **What fails while the GPU opens arrives from `App.run`** and no longer from `App.init`. Running the app
   again tries once more. A device that is lost while it opens is recovered as at any other moment.
4. **Nothing is said to the compositor about that frame until the device is open,** so a failure leaves no
   promise behind.
5. **Fontconfig is asked for its defaults with the configuration that we loaded.** The function that
   everybody uses, `FcDefaultSubstitute`, loads the one of the system again, with all its fonts. Only newer
   ones have the other, so it is looked for when the app starts, and an older Fontconfig still works.
6. `in_threads = false` does the same work in one thread, when the first frame needs it.

## Why

- Of 291 ms of CPU in the best of 14 starts, 175 were the driver opening the instance and the device. Most
  of it is time of the kernel, so no app avoids it. Another 100 were ours, and all of it was done in a row.
- With both at once and the fonts read once, the median of 18 starts went from 338 to 289 ms. zui took 274.
  In another 24, gpuzi took 241 and zui 235.
- The fonts went from 27 to 10 ms of CPU.

These times are from a busy computer. They say how the versions compare, and not how long a start takes. On a
quiet one, in turns, the start went from 212 to 195 ms with this and what came after it.

## What did not help

- **Opening only the driver of the GPU,** without the one in software: 243 ms against 241. It needs a
  variable of the environment that is not safe to change with threads, so it is not done.

## Consequences

- An app that did something special when there was no GPU did it after `App.init`, and has to do it after
  `App.run`. `docs/migrating.md` says it.
- Before the first frame there is a thread that talks to the driver. An app with its own threads does not
  notice.
- ADR 0073 still holds: the pipeline is made in another thread, now while the images of the window are made.