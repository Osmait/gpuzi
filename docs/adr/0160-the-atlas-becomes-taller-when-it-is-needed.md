# ADR 0160: the atlas becomes taller when it is needed

Status: accepted, 2026-12-30. Evidence: the simulator of the graphics card, where textures grow and fail to grow,
`golden.taller_in_flight`, two mistakes of `tests/faults.zon`, and the numbers below.
Closes: nothing.

## Decision

1. **The textures of letters and of pictures start with 512 rows** and all their width. `letters_side` and
   `pictures_side` say how tall they may become.
2. **One is asked to be twice as tall when something finds no place** and all that is there is in use, or when what has
   to leave was used by several frames, the last of them less than 240 frames ago. What was only in one frame, such as a
   chart that changes, or what was seen long ago, leaves as before.
3. **It happens before a frame and never inside of one.** The renderer waits for the frames on their way, makes the
   other texture, copies what there was and lets go of the old one. Everything stays in its place, so nobody has to know.
4. **Without memory for it nothing breaks:** the one that there is stays, as if the limit were lower.
5. **It never becomes smaller**, until the device is lost.
6. Not yet on a Mac, where they have all their height from the start: it could not be tried there.

## Why

A limit is what an app may need once, and all of it was taken from the start. A page of photos that asks for 4,096 has
64 MB there, and used a small part. With a lower limit it took less, but what had just left the window had to be made
again when it came back.

| A page of photos that is scrolled | 4,096 from the start | A limit of 2,048 | Now | GPUI 0.3 |
| --- | ---: | ---: | ---: | ---: |
| Memory of the graphics card, MB | 112 | 64 | 53 | 102 |
| One frame of each hundred, ms | 0.84 | 1.44 | 0.83 | 1.19 |
| Processor, of one core | 1.6 % | 3.4 % | 1.7 % | 3.8 % |

After ten seconds of scrolling and opening photos it is 109 MB, and 166 in GPUI. An empty app takes 47 there, and 66.

## Consequences

- The few frames in which it grows take longer, for the graphics card has to end the ones before.
- `Glyphs.add` may say `UploadsFull` for something that waits for a taller texture. The next frame has it.
