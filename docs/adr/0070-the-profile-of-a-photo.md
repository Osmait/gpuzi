# ADR 0070: a photo is shown with the colors that its profile says

Status: accepted, 2026-12-22. Evidence: the check `images.profiles`.
Closes: nothing.

## Decision

1. **The profile in a JPEG, a PNG or a WebP is read by our own code,** and the pixels are changed to sRGB once,
   when the file is loaded.
2. **Those with a curve for each channel and three colors are read, and those of grays with one curve.** They
   are the ones of cameras, phones and screens.
3. **A profile that is damaged, of another kind or of another space than the pixels is as none.** The photo is
   still shown.
4. **A profile that changes no number by more than one is left out,** which is the case of most photos.

## Why

- Phones take photos in Display P3. Shown as if they were sRGB, their colors are dull.
- LittleCMS would be another dependency. What is needed of it is a table for each channel and nine numbers.
- It is the judge: nineteen files are shown as it shows them. Without loss they are at most one away.

## Consequences

- What sRGB does not have is cut to the closest number of each channel. A screen with more colors does not get
  them.
- Not read: profiles with large tables, which are those of printers and of inks, those cut in several parts of a
  JPEG, and what a PNG says with `gAMA`, `cHRM` or `cICP`.
- A WebP that moves is shown without its profile.
- A photo of 1600 x 1200 takes 4 ms more to load when its profile changes something.
