# ADR 0002: frame pacing and generated bindings

Status: proposed, 2026-12-18. Evidence: `s1_s5_window` in the `phase-0` branch.
Closes: S5, D8.

## Decision

1. Generate the Vulkan and Wayland bindings at build time with vulkan-zig and zig-wayland, pinned to
   a commit.
2. The Wayland frame callback paces rendering, never the swapchain. At most two frames wait to be
   presented. The main thread waits only for events.
3. On resize, create the new swapchain from the old one, retire the old one, and destroy it once no
   frame can use it. Wait for the device only at shutdown.

## Why

With FIFO and a new size on every frame, 286 frames piled up and `acquire` blocked for over a second.
A new swapchain starts with an empty queue, so it gives no back-pressure. With the frame callback the
same case holds 60 frames per second with at most two pending frames.

## Consequences

- A hidden window gets no callbacks and therefore draws nothing.
- Use `VK_KHR_swapchain_maintenance1` where available to know exactly when to destroy a swapchain.
- On Zig 0.17 vulkan-zig comes from a compatibility branch. Moving to 0.18 means changing the pin.
- S1 stays open until it runs with the validation layers.
