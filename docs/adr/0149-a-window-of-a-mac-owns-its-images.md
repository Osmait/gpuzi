# ADR 0149: a window of a Mac owns its images

Status: accepted

Closes: nothing.

It takes the place of point 4 of ADR 0148.

## Decision

1. **A window of a Mac draws in images of its own,** which are `IOSurface`s, and gives them to a plain `CALayer`.
   There are three at most, and the third one is only made when the screen has not let go of the others.
   `ImageSet` decides, without Metal.
2. **A frame only paints what changed since its image was used.** `Damage` compares the shapes of two frames and
   gives one box around all that is different. All of it is painted when the background changes, when a glyph had
   to leave the atlas, when the window is seen through, and in an image whose memory was taken.
3. **While nobody draws, the images that are not seen may be taken by the system** for something else. It says so
   when the next frame asks for them.
4. **An image is given to the screen when the graphics card has its commands in order.** The screen is another
   program. From then on the system makes it wait by itself, and before that it could show what was there.
5. **The processor writes new glyphs in the atlas.** Only when a popup may still be drawn does the graphics card
   copy them, because nobody waits for popups.
6. **Popups keep the layer that lends images.** They are small and last little.
7. `IOSurface.framework` is linked. It is part of the system.

## Why

A `CAMetalLayer` lends three images, keeps them all while nothing moves, and says nothing of what was in them. So
each frame painted the whole window, and one that was late left the next ones waiting for each other. Firefox and
Ghostty give the layer images of their own too.

A chat app on a MacBook with a screen of 120 Hz, in a window of 1770 x 2154 pixels, one round of each:

| | Before | Now | GPUI |
| --- | ---: | ---: | ---: |
| Memory at rest | 97 MB | 68 MB | 86 MB |
| The most memory | 292 MB | 210 MB | 187 MB |
| Wake-ups in a second, fast scroll | 301 | 110 | 221 |
| Wake-ups in a second, slow scroll | 295 | 121 | 239 |
| CPU, fast scroll | 29 % | 31 % | 47 % |
| CPU, a message that is being written | 15 % | 12 % | 27 % |
| CPU of a frame, slow scroll, median | 1.02 ms | 1.16 ms | 1.65 ms |

Part of the fewer wake-ups is of the wait of the loop, which no longer sleeps to ask who has something.

## Consequences

- Waiting for the order of the graphics card takes 0.15 to 0.2 ms of each frame, and wakes up the thread once.
- Whoever adds a shape that paints out of its box says it in `Damage.box_of`. The check `golden.repainted` looks
  for pixels that change out of it, and the reference images of a Mac compare what a window shows with the same
  frame painted whole.
- A new size makes new images, as before.
- Linux and Windows still paint the whole window (ADR 0076).
