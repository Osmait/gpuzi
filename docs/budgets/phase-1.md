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
| CPU per frame, p99 | 11 ns per instance in S2, plus recording; S1 took 0.82 ms in all | Below 1 ms | 6.06 ms | 0.42 ms |
| GPU per frame, p99 | S1 took 0.03 ms without shadows. Ten shadows of half a window add about 0.1 ms | Below 0.3 ms | 6.06 ms | 0.06 ms |

The two times are the worst of five runs. The samples are in `evidence/G1.4-run-*.txt` and
`evidence/G1.5-run-*.txt`. Rows without a figure were not measured.

| Run | Frames | CPU p50 | CPU p99 | CPU max | GPU p50 | GPU p99 |
| --- | --- | --- | --- | --- | --- | --- |
| 1 | 4,920 | 0.108 ms | 0.418 ms | 2.622 ms | 0.057 ms | 0.058 ms |
| 2 | 4,950 | 0.102 ms | 0.157 ms | 0.242 ms | 0.057 ms | 0.057 ms |
| 3 | 4,950 | 0.102 ms | 0.164 ms | 0.306 ms | 0.057 ms | 0.058 ms |
| 4 | 4,951 | 0.101 ms | 0.159 ms | 0.310 ms | 0.057 ms | 0.057 ms |
| 5 | 4,944 | 0.102 ms | 0.228 ms | 1.007 ms | 0.057 ms | 0.057 ms |

## What the runs do not show

- The computer was still busy with other work during run 1: its load average was 14.7, and 1.8 by run 5.
  That run has the worst times and 30 frames fewer than the 4,950 of a screen at 165 Hz.
- Only scale 1 was measured. The protocol also asks for a fractional scale.
- They do not include the delay until the picture reaches the screen.

## What could make this wrong

- Shadows cover more pixels than their rectangle. Many large ones would cost more than the rest together.
- The CPU figure of S1 includes a driver that was never idle. A real app draws rarely, and waking up
  could cost more.
- Software Vulkan, used for the reference images, is much slower. It has no limit here.
