# S5 and S1: bindings and a resizable window

Throwaway code. It answers two questions from phase 0 of the plan.

- **S5, passed.** vulkan-zig and zig-wayland generate, compile and run with Zig 0.17.1.
- **S1, passed except for one pending check.** A Vulkan window resizes correctly on Hyprland with an
  NVIDIA GPU, with zero validation errors. The content never flickers; the right and bottom edges lag by
  a few pixels while resizing, much like those of a GTK window. See "Flicker".

## Run

```sh
zig build -Doptimize=ReleaseSafe
./zig-out/bin/window 5 fifo self 1000            # new size on every frame
./zig-out/bin/window 8 fifo self 1000 unpaced    # reproduces the stall described below
S1_VALIDATION=1 ./zig-out/bin/window 5 fifo self # needs vulkan-validation-layers
python3 scripts/settle_check.py                  # resizes only its own window; needs grim
python3 scripts/resize_check.py fifo demand
```

Needs `glslc`, `wayland-client`, `wayland-protocols` and the Vulkan loader.

## Pinned dependencies

| Package | Source | Commit |
|---|---|---|
| zig-wayland | codeberg.org/ifreund/zig-wayland | `ac0875b` |
| vulkan-zig | github.com/Snektron/vulkan-zig, branch `zig-0.17-compat` | `5fdcec2` |
| Vulkan-Headers (only `vk.xml`) | github.com/KhronosGroup/Vulkan-Headers, 1.4.363 | `6802bb4` |

vulkan-zig `master` already requires Zig 0.18-dev, so 0.17 depends on a compatibility branch.
zig-wayland's `ref_all` test passes; its snapshot test fails because the expected file is stale (two
lines written differently, same meaning).

## Results

Ryzen 5 5600X, RTX 5060 Ti, driver 620.85.02, Hyprland 0.57.2, 60 Hz monitor, scale 1, 1,000
rectangles with rounded corners, border and shadow. Full output in `results.txt`.

| | p50 | p99 |
|---|---|---|
| CPU per frame, fixed size | 0.09 ms | 0.82 ms |
| CPU per frame, new swapchain on almost every frame | 0.81 ms | 1.58 ms |
| GPU per frame | 0.03 ms | 0.03 ms |
| Creating a swapchain | 0.71 ms | 1.49 ms |

- 60 frames per second while changing size on every frame, at most one refresh missed per run.
- At rest, the edge frame is correct in 30 of 30 sizes. Sizes 1x1 and 20x20 work. Closing works.
- After one jump the window settles in 563-657 ms. A Qt window settles in 567-651 ms: that is
  Hyprland's own animation.
- During a continuous resize, no capture inspected was blank or had distorted content. Until the new
  buffer arrives, Hyprland repeats the last pixels on the right and bottom edges (median 19 px). GTK4
  and Qt windows also show stretched or cut edges in this test.

## Validation

`vulkan-validation-layers` 1.4.363.1, also with synchronization validation
(`VK_LAYER_VALIDATE_SYNC=1 VK_VALIDATION_VALIDATE_SYNC=1`). Zero messages in FIFO and in mailbox with a
new size on every frame (660 frames each), in `resize_check.py` and `settle_check.py`, at 1x1, and at
shutdown. These runs were on the 165 Hz monitor and held 165 frames per second.

Two broken copies show that the layers were looking: without the transition to `PRESENT_SRC_KHR`
there were 10 messages, and without the write barrier there were 20 about `WRITE_AFTER_WRITE`.

## Flicker

`scripts/flicker/record.py` resizes the window over a plain green backdrop and records at about 160
frames per second; `edges.py` examines each frame. `direct` turns off Hyprland's animation for the
window, which is close to dragging with the mouse. `gtkwin` is a GTK 4 window with the same edge.

| | Frames | Content lost | Far edge exact | Cut | Extra px, p99 |
| --- | --- | --- | --- | --- | --- |
| ours, direct | 833 | 0 | 48% | 36% | 10 |
| GTK, direct | 817 | 0 | 30% | 51% | 19 |
| ours, animated | 796 | 0 | 13% | 59% | 31 |
| GTK, animated | 796 | 0 | 14% | 58% | 24 |

Two copies that break one frame in 97 show that a single bad frame is noticed: 8 and 9 were found.
The left and top edges are always right. The right and bottom ones alternate between exact, cut and
stretched, because Hyprland shows the new size before the new image arrives. That cause is an
inference from GTK doing the same.

Frames in which the window reached the limit of the analyzed area were left out (16 to 20%). Two
earlier versions of the analysis were discarded: they could not tell the broken copy from the good one.

## What we learned

1. **The swapchain does not pace frames during a resize.** Each new swapchain starts with an empty
   queue, so FIFO stops holding the program back. Without pacing, 286 frames piled up and `acquire`
   then blocked for over a second. Waiting for the Wayland frame callback keeps at most 2 pending.
2. Resizing needs no `vkDeviceWaitIdle`: retire the old swapchain and destroy it some frames later.
   Presents are not fenced here, so the delay is a guess; `VK_KHR_swapchain_maintenance1` makes it exact.
3. Wait in `poll`, where events arrive. Never wait in `acquire`.

## Not covered

Fractional scale (both monitors use 1), moving between monitors, Mesa, device loss, long runs.

Two early measurements were wrong and were discarded: a tiled window ignores the resize, so it always
looked correct; and the first script judged "at rest" before the animation ended.
