# ADR 0096: a window and a channel are not the same number

Status: accepted, 2026-12-23. Changes the interface of ADR 0075. Evidence: `compile_errors.channel_for_window`.
Closes: nothing.

## Decision

1. **`WindowIndex` says which window, and `ChannelIndex` which channel**, in the interface and in every layer.
   Both are an `enum(u8)` without a name for each value, so neither takes the place of the other or of a number.
2. **`.of(1)` makes one and `.index()` gives its number.** The window that the app opens with is `.main`.
3. **The simulator keeps plain numbers in its traces**, and makes the types where it talks to the library.

## Why

- Both were a `u8`, next to other things that are counted, such as the popups of a window. The compiler took a
  channel for a window without a word.
- It breaks what apps write, so it has to be before 1.0.
- A trace is a file that has to be read for years, also those of failures that were fixed long ago.

## Consequences

- An app writes `.of(1)` where it wrote `1`. `docs/migrating.md` says it.
- `.of` takes any number up to 255. Whether the app reserved that window is still seen when it runs.
