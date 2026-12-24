# ADR 0040: PngSuite checks the PNG decoder

Status: accepted, 2026-12-21. Evidence: the check `images.png_suite`.
Closes: nothing.

## Decision

1. **PngSuite lives in `tests/png_suite`.** The 176 files of Willem van Schaik's suite, version
   2017-07-19, come with their license and their description as they were published. It is test data,
   not code: nothing of it is built into gpuzi. Its license allows using, copying, changing and
   sharing the images for any purpose, and it stays next to them in `PngSuite.LICENSE`.
2. **The pixels it must give were found by another decoder.** A script in Python read each file with
   a decoder of its own, written from the specification, and checked the result against Pillow 13.0.
   `expected.zon` keeps, for each file, its size and the SHA-256 of its pixels in 8-bit RGBA with
   straight alpha, or that it must be refused. The check in `tests/images` reads every file with
   `scene.png` and compares; it needs no Python. The script is not in the repository, because tools
   here are written in Zig: it was run once, and the suite does not change. Its rules are the next
   point, and anybody can write them again to check the numbers.
3. **The rules are the ones of `scene.png`.** A sample of 1, 2 or 4 bits becomes 8 by scaling, one of
   16 by rounding. A transparent key is compared at the depth of the image. Gamma, color spaces and
   the background color are not applied: an app that draws images gets the numbers in the file.
4. **The files whose names start with `x` are damaged on purpose, and each one must be refused.** The
   other 162 must be read.
5. **What is wrong and takes nothing from the picture does not refuse it.** These are read. Pillow
   opens all of them too:
   - More data than rows. What is after the last row is not looked at.
   - No `IEND`, when the file ends after a whole chunk and the data is complete.
   - `tRNS` after the data, which is used as if it were in its place, because it says what the picture
     should be. libpng leaves it out.
   - `tRNS` with more values than the palette has colors. The ones that are left over say nothing.
     libpng leaves all of it out.
   - A pixel with a color that is not in the palette, which is black, as in libpng.

   Still refused on purpose: a wrong sum in any chunk, a chunk that is cut, also the last one, data that
   is not together, rows that are missing, and a palette after the data or after its `tRNS`. There a part
   of the picture is lost, or the file was damaged on its way and nobody knows what else changed.

## Why

- U1 asked for PNG files "of every kind that the format allows". Our own encoder in `tests/images`
  makes every color type and depth, but it shares our reading of the specification. PngSuite was made
  by somebody else to find exactly the mistakes that a reading of one's own hides: odd sizes against
  the passes of interlacing, every filter, chunks in unusual orders, many small `IDAT`, chunks that a
  decoder must skip, palettes with and without transparency.
- A second decoder that is ours too would repeat our mistakes, so Pillow judges it. It agrees byte
  for byte up to 8 bits. At 16 bits Pillow keeps the high byte instead of rounding, so one apart is
  allowed there, and gray of 16 bits is compared before scaling. For gray of 1, 2 or 4 bits with a
  transparent key Pillow scales the samples but not the key, so no pixel would ever be clear; the
  script compares the colors with Pillow and the alpha with the key scaled the same way. The
  description of the suite says that those files have transparent parts, so Pillow is the one wrong.
- The suite is 752 KB in the repository, and it does not change: its last version is from 2017.

## Rejected

- **Downloading it while checking.** CI would depend on a web site, and a change there would break
  or silently change the check.
- **Keeping its pixels instead of their digests.** It would add several megabytes to say the same.
- **libpng as the judge.** It is a library that this project does not use, only to write numbers once.
