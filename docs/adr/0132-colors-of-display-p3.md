# ADR 0132: an app may have the colors of Display P3

Status: accepted, 2026-12-24. Evidence: `W10` in the plan.

Closes: nothing.

## Decision

1. `Ui.Options.colors` says what the numbers of the colors of the app are: `.srgb`, as until now, or
   `.display_p3`. It holds for every window and popup, and does not change while the app runs.
2. With `.display_p3`, what the app writes itself is in those numbers: its colors, the pixels that it gives to
   `load_rgba`, and what it draws. `Color.from_srgb` gives the numbers of a color that is known in sRGB.
3. What comes from elsewhere looks as it did: photos and drawings from files, emoji and videos are turned into
   those numbers. A photo with a profile keeps the colors that sRGB does not have.
4. On a Mac the layer says which numbers it has. On Linux the driver of Vulkan tells it to the compositor, when
   the images of a window are asked for in `VK_COLOR_SPACE_DISPLAY_P3_NONLINEAR_EXT`.
5. Where the driver does not offer it, because the compositor does not know these colors, the graphics card
   turns every pixel into sRGB at the end.
6. A PNG that such an app copies says its colors in a `cICP` chunk, which the reader understands too.

## Why

- **The atlas keeps eight bits for each color.** P3 has the same curve as sRGB and is a little larger, so the
  steps between two colors are a little larger too, and nobody sees them. More bits would take twice the
  memory of every image, for all apps.
- **One kind of numbers for the whole app.** To mix two colors they have to be of the same kind. If each color
  said its own, every primitive would carry it to the shader.
- **What is not of the app is changed when it is read**, once for each image and not in each frame. Only a
  video is changed in the shader, because all of it is new each time.
- **Other libraries say that the layer is P3 and change nothing else.** Then every photo and every emoji is
  stronger than it was made.
- **The driver tells the compositor, and not gpuzi.** `wp_color_manager_v1` takes one description for each
  surface. The driver of NVIDIA gives its own, also for sRGB, so a second one ended the connection when it was
  tried.

## Consequences

- The controls and themes of gpuzi are written as numbers, so they are a little stronger in such an app.
- What is mixed, such as a gradient or something half clear, is mixed in the numbers of P3.
- Where the card turns them into sRGB, a color that sRGB does not have becomes the closest one, and each pixel
  that is half clear is divided and multiplied by its alpha. An app with `.srgb` pays nothing for any of it.
- A picture that such an app paints of itself without a window has its numbers, those of P3.
- An app with these colors asks the drivers once more at the start, which the others do not.
- Known colors are drawn and read back on both systems. Nobody has compared both kinds on a screen by eye.
