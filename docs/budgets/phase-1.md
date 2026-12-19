# Budget of phase 1: window and scene

Written on 2026-12-18, before building it. On closing the phase, the last column gets the measurements.

The load is the one of the criteria: 1,000 rectangles, some with a shadow, in 1920 x 1080 at 165 Hz. All of
them are written again on every frame, which is the worst case.

| Resource | How it is worked out | Estimate | Limit | Measured |
| --- | --- | --- | --- | --- |
| Instances | 8,192 × 64 B × 2 frames in flight | 1 MiB | 1 MiB | |
| Swapchain | 1920 × 1080 × 4 B × 3 images | 24 MiB, by the driver | None of ours | |
| Our memory after `init` | Nothing is reserved | 0 B | 0 B | |
| Writes to the GPU | 1,000 × 64 B × 165 | 10 MB/s | None | |
| CPU per frame, p99 | 11 ns per instance in S2, plus recording; S1 took 0.82 ms in all | Below 1 ms | 6.06 ms | |
| GPU per frame, p99 | S1 took 0.03 ms without shadows. Ten shadows of half a window add about 0.1 ms | Below 0.3 ms | 6.06 ms | |

## What could make this wrong

- Shadows cover more pixels than their rectangle. Many large ones would cost more than the rest together.
- The CPU figure of S1 includes a driver that was never idle. A real app draws rarely, and waking up
  could cost more.
- Software Vulkan, used for the reference images, is much slower. It has no limit here.
