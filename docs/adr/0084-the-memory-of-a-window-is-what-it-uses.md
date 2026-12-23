# ADR 0084: the memory of a window is what it uses

Status: accepted, 2026-12-22. Evidence: the app of S6 in turns with the version before and with zui, on a busy
computer.
Closes: nothing.

## Decision

1. **What is reserved for a window asks for small pages.** Linux may give pages of 2 MB, and counts all of
   each one from its first byte. gpuzi reserves for the limits and writes little of it (ADR 0072), so most of
   those pages were empty.
2. **The memory of a long description goes back to the system** after 32 short ones in a row. The first
   description of a window has all its elements, and later ones only what changes. A short one needs an eighth
   of the longest, or less, and less than 1 MiB is not worth a call.
3. **Both are advice.** A system that ignores them uses more memory, and nothing else changes.
4. The allocator of the app is still the one that reserves and frees. The one that asks for small pages is
   only around it while the window is created.

## Why

- The app of S6 had 132 MB, and zui 104. Of what it had, 36 MB were in pages of 2 MB. With small pages it has
  117 MB.
- 10 MB more were the first description, with some 30,000 elements. After moving the mouse over the side bar
  the app has 109 MB.
- ADR 0072 says that giving memory back was tried, and that taking it again costs over a millisecond. It was
  given back each time then. Now it happens once in 32 descriptions at most, and not while long ones come.

## What it costs

In six rounds of the same clicks, in turns, the main thread took the same with both, within what a busy
computer moves it: a light in the side bar 599 µs and 554 before, sorting 3.9 ms and 3.9, a filter 3.4 ms and
3.7. On a quiet one, in five rounds in turns with the version of before, no step was slower by more than the
rounds differ, and the memory went from 140 to 121 MB.

## Consequences

- An app with few elements sees no change from the second part: its longest description is too small.
- What a window keeps of its elements, its texts and its layout stays, because it is in use.
