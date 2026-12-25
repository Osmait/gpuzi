# ADR 0130: videos

Status: accepted, 2026-12-24. Evidence: `W8` in the plan.

Closes: nothing.

## Decision

1. `context.show_video(index, frame)` changes what one of up to four videos shows. An element shows it with
   `Image.video(index)`, with the corners, the fit, the pose and the opacity of any other image.
2. Nothing is described again. Only the windows whose last frame named that video draw another one.
3. A frame is RGBA, BGRA, NV12 or I420 in memory, or a `CVPixelBuffer` of a Mac. The app says in
   `Ui.Options.videos` how large the ones in memory may be. The shader turns light and color into red, green and
   blue, with the matrix of BT.601, BT.709 or BT.2020.
4. Each window has its own textures, from the first frame in which it shows a video.
5. gpuzi does not open files, decode, or play sound.

## Why

- **A video is not a photo that changes.** Photos go in pieces of 128 pixels to an atlas, a few in each frame,
  because they stay. A video is another picture each time, and all of it has to arrive at once.
- **It has its name among the images.** So the element, the layout and what a screen reader hears have nothing
  new, and `Element` is not larger.
- **Light and color go as they come.** They take less than half of the bytes of RGBA, and every decoder gives
  them. Turning them into RGBA is what a graphics card does best.
- **A `CVPixelBuffer` is not copied.** It is already in memory that the graphics card reads. On Linux the same
  thing is a DMA-BUF, which needs extensions of Vulkan that not every driver has. It can be one more kind of
  frame later without changing anything else.
- **Four.** The shader chooses the texture with a number that is not the same for all the shapes, which not
  every graphics card can do, so it has a branch for each one. An app with a wall of cameras would need another
  way.

## Consequences

- One in memory is copied twice: when the app gives it, and to where the graphics card reads. The first copy is
  what lets the app use its memory again at once, and a window that lost its device show the video again.
- A `CVPixelBuffer` whose rows the graphics card cannot read is refused by `show_video`. Metal draws some of them
  wrong without saying anything. If one cannot be drawn later, its box is empty in that frame, and the app goes on.
- A room may be larger than the largest image of the graphics card, which nobody knows until the first frame. Its
  texture is then as large as it can be, and only a frame that is larger than that is left out.
- An app without videos reserves nothing, and its frames do no work for them.
- What is between two texels is a straight line in both ways, also when the video is much smaller than it is. A
  frame of 4K in a small box may shimmer.
- Colors are not turned from the primaries of BT.2020 or from HDR, so those videos look paler than they should.
- `golden.videos` compares every kind of frame on both systems, and `golden.videos_in_flight` changes two videos
  at their own pace while the last frame may still be read. The copies wait for that frame with the same barrier
  as the atlas. Taking the barrier away was tried, and no test noticed it.
