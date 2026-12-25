# ADR 0142: A window paints itself into a picture

Status: accepted

Closes: nothing.

## Decision

1. **`context.paint_window(window, handler)` asks for a picture of an open window.** The handler gets a
   `WindowPicture`, which is its size in pixels, and `context.told()` has the pixels while it runs.
2. **It is made right after the next frame of the window that has everything**, from the shapes of that same frame, with
   the renderer and the glyphs of the window. They are drawn once more into an image of its own, which is read back.
   Nothing is described or laid out again.
3. **What floats is in it**, also what has a popup of its own on the screen.
4. **The app waits for the GPU there.** The picture lives until the handler returns.
5. **The handler always runs once.** `is_painted()` says no when the window closed, was never open, or the GPU had no
   room. Who asks again for the same window before its frame takes the place of who asked before, as with a paste.
6. **The Vulkan and the Metal targets share the picture with `Offscreen`**, which draws an app without a window.

## Why

- GPUI can give an image of a window, and here an app had to make a second `Ui` with a copy of its state, which is a lot
  to ask for a button that says "save as an image" (#173).
- Reading back the image of the window itself would need that every window asks the driver for images that can be read,
  for something that most apps never do. And a compositor does not have to allow it.
- A second renderer would have an atlas of its own, and every letter would have to be made again. The one of the window
  has just drawn exactly these shapes.
- The pixels are bytes that a handler is told, as with a paste, so nobody has to free them.

## Consequences

- The first picture of a window reserves room for its shapes in the GPU, as the first popup does, and it stays.
- A recording does not have the pixels. An app that is played again hears the right size, with all of it clear.
- The colors are those of the window. Where the desktop shows Display P3, `is_display_p3` says so.
