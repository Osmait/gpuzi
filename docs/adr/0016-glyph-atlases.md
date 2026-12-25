# ADR 0016: two atlases of glyphs, read texel by texel

Status: accepted, 2026-12-19. Evidence: the system `gpu` of the simulator, `tests/faults`, the reference
images and `zig build measure-glyphs`.
Closes: nothing.

## Decision

1. Two textures hold every glyph: letters with one byte per texel, and pictures with four. Their size is
   fixed when the app starts. Colors of pictures come already multiplied by alpha.
2. An atlas is a grid of tiles of 8 texels. A glyph takes whole tiles, wherever the first free place is.
3. When there is no room, the glyph that was used longest ago leaves, and then the next one. What the frame
   being built or a frame in flight uses never leaves [A10].
4. **The app asks for each glyph in each frame.** A place is good for one frame. Asking is also what keeps
   the glyph there.
5. The shader reads exact texels, without a sampler. A glyph starts at the nearest whole pixel and keeps the
   size it has in the atlas.
6. The pixels of new glyphs travel with the frame that needs them, at most 256 KiB. A glyph that does not
   fit is left out, the frame is shown, and the app is told whether another frame would help.
7. After losing the device both atlases are empty. The app adds its glyphs again, because `find` no longer
   finds them.
8. **There is no new queue for destruction** [A11]. The only thing that is destroyed while the GPU works is
   an old swapchain. Seven may wait at most, and then no new one is created.

## Why

- Places of one size for each kind of glyph waste whole pages when there are many sizes. Rows of glyphs
  cannot free a single one. Looking at every tile is simple, and "full" means that there is no place. With
  the default size and no room left, adding a glyph takes about a microsecond.
- With places that are asked for again in each frame, throwing a glyph away needs no message to anybody.
  `Recorder` refuses a frame with a glyph that was not asked for.
- A sampler mixes neighbours when a glyph is not on whole pixels. Exact texels cannot, so the atlas needs no
  border around each glyph. Text between two pixels needs a glyph drawn for that position, and that is for
  whoever draws glyphs.
- FreeType gives color glyphs multiplied by alpha, and making them smaller is only right in that form.
- A failed glyph leaves a hole for one frame. Waiting for the next frame would leave the whole window late.
- A queue for textures that are never destroyed would be code without a use. With atlases that grow it
  would be needed.

## Consequences

- Looking up 14,400 glyphs takes about 0.08 ms of each frame that shows them.
- One glyph asked for before the frame is abandoned stays until the frames before it are finished, although
  none of them uses it.
- A glyph larger than its atlas, or than 256 KiB, is never shown. The app does not get an error of its own
  for that: it is `AtlasFull`, and no other frame is wanted.
- When the letters that are seen at once do not fit, some are missing. One that was drawn for another part of
  a pixel is shown with those pixels, less than a pixel away from its place. The window says it once in the
  log, with the name of the limit. It remembers how large the ones without room are, so it draws only the
  first one of each size again to know that there is still none. The other windows have as much room for
  letters as the first one, 4 MiB: one of 1,024 by 1,024 had not enough for a page of Chinese.
- Glyphs whose sides are not multiples of 8 waste part of a tile. One of 9 x 13 takes as much as one of
  16 x 16.
- `Recorder` cannot tell that a place now belongs to another glyph if this frame asked for that other one
  too. The scene would have to say which glyph it meant.
- The texture is shared by the frames in flight, so an upload waits on the GPU until the frame before has
  read it.

## Revisit if

- Text that moves slowly looks shaky, because each glyph jumps from pixel to pixel.
- A window of Chinese text brings more than 256 KiB of new glyphs often enough to see holes.
- Images arrive. They are large, come and go, and will need the queue of A11.
