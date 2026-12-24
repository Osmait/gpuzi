# ADR 0125: BMP, TIFF, ICO and PNM, with readers of our own

Status: accepted, 2026-12-24. Evidence: `images.other_kinds`, with 37 files that other programs read too.

Closes: nothing.

## Decision

1. **Four readers more**, in `scene`, with no memory of their own: BMP, TIFF, icons and cursors of Windows, and the
   family of PBM, PGM, PPM and PAM.
2. **They enter where the others do**: `load_image`, and `gpuzi.photo` for a thread of the app.
3. **Of a file with several pictures one is read.** The largest one of an icon, and the first one of a TIFF.
4. **They are kept smaller as a JPEG is**, with `kept_side_max`. All of the picture goes into the room first, and
   then each square of it becomes a pixel.
5. **What is left out is `error.Unsupported`**: a TIFF of a fax, with a JPEG inside, with numbers that are not
   whole, or of more than 4 GB, and a BMP with a JPEG or a PNG inside.

## Why

- GPUI reads them, with a library. A file manager, a scanner or an old program gives them, and an app that shows
  what a person has cannot choose the kinds.
- They are simple, so a reader is a few hundred lines. The ones that were there already had what is hard, which is
  Deflate, profiles and turning a photo.

## Consequences

- The check of the images reads each file and compares it with a PNG that another program made from it: Pillow, or
  ImageMagick where Pillow does not read all. Then it reads thousands of damaged copies.
- The two programs do not agree in three things. Of 5 bits made 8, gpuzi rounds as ImageMagick does. Of a gray where
  zero is white, and of the mask of a cursor, gpuzi does what the format says.
- A pixel of 32 bits in a BMP that does not say which ones are alpha is opaque. In an icon they are alpha, unless
  all of them are zero, and then the mask says it.
