# ADR 0061: JPEG, WebP and GIF are read by our own code

Status: accepted, 2026-12-22. Evidence: the checks `images.photos` and `faults.photos`, `golden.photos` and
`src/runtime/images_test.zig`.
Closes: nothing.

## Decision

1. **The readers are ours, in `src/scene`,** as those of PNG and SVG are. The maintainer chose it. No library
   comes in, they ask for no memory, and a damaged file is an error.
2. **What is read:** JPEG, baseline and progressive, in gray, color and ink, with any sampling and turned as
   the camera was held. WebP with loss, without it and with transparency. GIF. The last two also when they
   move. Not read: JPEG of 12 bits, without loss or with arithmetic coding, which no camera writes.
3. **One function loads them all.** `load_image` looks at the first bytes. An app does not know what it has.
4. **`kept_side_max` keeps a large photo smaller,** at a half, a quarter or an eighth. A photo of a phone
   takes 48 MB whole, and 3 MB at a quarter. A JPEG is never worked out whole for it.
5. **On the screen a photo goes in pieces of 128 pixels to the atlas of pictures,** each one made smaller on
   its own, and only those that are seen. With the usual limits a frame brings four, so a photo appears little
   by little and no frame waits for it. An app of photos asks for a larger atlas and more bytes in each frame.
6. **One that moves keeps its file, the frame that is seen and what is under it.** The next frame is read when
   it is painted after its time. When nobody sees it, nothing is read and nobody wakes up.
7. **The file is read by whoever loads it, at that moment.** `gpuzi.photo` has the same reader for an app that
   wants to do it in a thread of its own, and then gives the pixels to `load_pixels`.

## Why

- Each library would be one more thing to install, to build and to trust with files that come from anywhere.
  libwebp and libjpeg have had mistakes that a file could use to run code. Here a wrong index stops the app
  in a safe build, and the memory of a photo is only the one that the app gave.
- The three formats are finished: what is read today will be read in ten years.
- It costs about 4,000 lines and not speed. A photo of 1600 x 1200 takes 10 ms as a JPEG and 27 ms as a WebP,
  and 27 ms and 19 ms with the Pillow that this computer has, which uses libjpeg-turbo and libwebp.

## How it is known to be right

- `tests/photos` has 30 small files of our own, and next to each one what another program read in it:
  libjpeg-turbo, libwebp or ImageMagick. What has no loss has to be the same. The colors of a WebP may be 2
  apart of 255, because its format does not say how to round, and those of a JPEG 3.
- Before that, 483 JPEG files, 873 WebP files and 54 that move were compared in the same way, once. They were
  made by a program and are not in the repository.
- The check reads 83,000 damaged copies of those files in each run. Ten million were read once. They found
  two sums that went over their size.

## Consequences

- The colors of a JPEG that come every four pixels are mixed here, and libjpeg repeats them. Ours are
  smoother and up to 80 of 255 apart, in files that nearly nobody makes.
- A GIF whose canvas says that a side of it is zero has there the side that its first frame needs, as in
  Pillow. The rest of what is wrong in a GIF refuses it.
- A GIF whose first frame asks to go back to what was before it goes back to nothing. ImageMagick and Pillow
  leave the frame.
- Profiles of color are not read, so a photo of a wide screen looks a little less vivid than it should. PNG
  has the same limit (ADR 0040).
- A photo that is shown larger than it is shows its squares.
- The numbers of `webp_tables.zig` are the ones of RFC 6386. Any reader of the format has them.
