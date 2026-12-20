# ADR 0034: images with room for the next size

Status: accepted, 2026-12-20. Evidence: the system `gpu` of the simulator and `zig build test -Dmodule=faults`.
Closes: nothing.

This changes point 3 of ADR 0002, which made a new swapchain for each new size.

## Decision

1. **The images of a window may be larger than the window.** A frame is drawn from the first corner, and
   `wp_viewport` tells the compositor which part to show. What is left over gets the background.
2. **Only a window that has changed its size gets room.** The first images are exact. The next ones are
   rounded up, each side by its own: to 64 pixels for a short side, and by at most a quarter for a long one.
3. **They are made again when the window no longer fits, or when the room is more than two steps too much.**
4. **If a frame is lost, the part shown is the smallest one of it and of the frame before.** Nobody knows
   which image the compositor has at that moment, and to ask for more than there is ends the connection.
5. **Without `wp_viewport` nothing changes**: the images are exact.

## Why

In gui-bench, with 3,000 orders, a change of size took 4.6 ms. Describing, laying out and painting took 1.6
of them. The rest, from 2 to 13 ms each time, was asking the driver for four images and giving back the old
ones. With room, a window that grows 640 pixels asks for images 5 times instead of 80, and the same step
takes 2.3 ms.

- The compositor already stretches or cuts images with this protocol, and gpuzi used it for the scale.
- To always ask for the size of the screen would be simpler, but a small window would take the memory of a
  large one.

## Consequences

- A window that grew holds images with up to half as many pixels again, and one that shrank, up to three times
  what it needs. A tiled window that never changes holds what it needs.
- One that asks for images still takes longer than its neighbors. That is a frame in every 64 pixels or more.
