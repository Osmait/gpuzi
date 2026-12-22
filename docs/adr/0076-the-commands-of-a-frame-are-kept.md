# ADR 0076: the commands of a frame are kept

Status: accepted, 2026-12-22. Evidence: the check `commands_say_the_frame` of the system `gpu` of the
simulator, the reference images with the validation layer, and the times below.
Closes: nothing.

## Decision

1. **The commands that draw a frame are recorded once for each slot and image,** and sent again while the
   sizes, the offset and the color behind are the same. `KeptCommands` decides it, without Vulkan.
2. **How many shapes there are is in the memory of the frame,** and the GPU reads it from there. So it changes
   without recording.
3. **New pixels for the atlas go in commands of their own,** before the others and in the same submit.
4. **Before an image is destroyed, its commands are forgotten.** Vulkan gives its handle to another one.
5. **A slot keeps 8.** When there is no place, what was sent longest ago goes.
6. **A popup keeps nothing.** Its images come and go with its size, and it draws seldom.

## Why

- Each frame said the same to the driver. With the mouse over the table of the app of S6 that took more than
  writing what the frame shows.
- Median of a frame in a window of 1280 x 800, with both versions in turns, three rounds. One round of the
  mouse before the change was disturbed by other programs and is not counted:

| | Record | Submit | The whole frame | CPU of the process, for each frame |
| --- | ---: | ---: | ---: | ---: |
| Mouse, before | 25.7 µs | 22.7 µs | 151 µs | 235 µs |
| Mouse, now | 0.2 µs | 24.4 µs | 127 µs | 200 µs |
| Scroll, before | 16.3 µs | 19.9 µs | 137 µs | 174 µs |
| Scroll, now | 0.1 µs | 19.6 µs | 120 µs | 153 µs |

- Drawing only the part of the window that changed was the other way. It saves time of the GPU and none of the
  CPU, because the driver takes the same for a small area.

## Consequences

- Whoever adds to the frame something that changes has to put it in the memory of the frame, or in
  `SaidCommands`, which makes the commands be recorded again.
- The time of the GPU that `duration_ns` gives no longer has the copies of new glyphs, which only some frames
  have. Times of the GPU from before this are not comparable in those frames.
- The driver keeps up to 16 recorded lists for each window.
