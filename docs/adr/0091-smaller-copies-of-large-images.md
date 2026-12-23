# ADR 0091: a large image keeps smaller copies of itself

Status: accepted, 2026-12-23. Adds to ADR 0061.

Closes: nothing.

## Decision

- An image whose shorter side has 256 pixels or more keeps two copies, at a quarter and at a sixteenth of
  each side. They are made when it is loaded. What is painted on the screen starts from the smallest copy
  that is not smaller than it.
- The copies have room of their own, reserved at the start: a fourteenth of `pixels_bytes_max`. An app does
  not have to count them in its limits.
- An image that moves has no copies, because each of its frames would need them again.
- `gpuzi.photo` also reads a PNG, always whole, so that an app can read any of the files in a thread of its
  own.

## Why

A thumbnail of 128 pixels went through every pixel of its photo, in the middle of a frame, and the limit of
each frame only counts the pixels that it writes. A page of thumbnails of large photos stopped the window.
With the copies, a pixel of the screen comes from 25 pixels at most, down to a sixteenth of the size.

A copy at a half would take a fourth more memory, and one at a quarter already leaves little to go through.

## Consequences

- Loading an image also goes through its pixels once more. For a large one an app does the rest in its own
  thread with `gpuzi.photo`, and `load_pixels` still makes the copies in the thread of the window.
- A thumbnail is the average of averages, so a byte may differ by one or two from what it was.
