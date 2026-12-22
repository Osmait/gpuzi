# Budget of phase 5: measurement

Written on 2026-12-19, before building it. On closing the phase, the last column gets the measurements.

The load is the one of G5.1: a list of 3,000 rows with a real label in each, and a text field over it, in a
window of 1920 x 1080. Apart from it, an hour of work in the search tool, for what is recorded.

| Resource | How it is worked out | Estimate | Limit | Measured |
| --- | --- | --- | --- | --- |
| Recording, each event | 1 B for the kind, 8 for the time and up to 30 of its own | 20 B | 64 B, and the bytes of a line | 19 B for a move with its turn |
| Recording, an hour | The mouse moves in a third of the frames, 60 times per second: 72,000 moves and as many ends of a turn | 2 MiB | What the app gives | 1.3 MiB |
| CPU, recording one event | It copies some 20 B | Below 0.001 ms | 0.01 ms | 0.00001 ms |
| Undo of a field | What was erased and where, up to 64 steps, reserved with the field | 8 KiB | 64 KiB | 9.3 KiB by default, and 33.3 KiB for the longest field |
| Text that is being composed | What an input method shows before it is accepted. Wayland sends 4,000 B at most | 4 KiB | 4 KiB | 3.9 KiB, checked when compiling. At most 3 KiB are written at once |
| Our memory after `init` | Nothing is reserved | 0 B | 0 B | |
| CPU, the cursor moves with 3,000 rows | The field is described and painted again. In phase 4 it took 0.03 ms alone | Below 0.1 ms | 1 ms [G5.1] | 0.12 ms at p50 and 0.29 ms at p99, see below |
| CPU, one step of scroll with 3,000 rows | In phase 4 it took 0.17 ms with 100,000 rows and a window half as large | Below 0.4 ms | 1 ms [G5.1] | 0.17 ms at p50 and 0.48 ms at p99, see below |

The limit of G5.1 is for the p99 of five runs with the protocol of K14.

## G5.1 on a real screen

Taken on 2026-12-22 with the commit `d7d2df2` and the protocol of K14: 1920 x 1080 at 165 Hz, scale 1, Hyprland
0.57.2, NVIDIA 620.85.02, Ryzen 5 5600X, RTX 5060 Ti and the governor `performance`. Every run has 4,950 frames
or more. The p99 of the whole frame in each of the five runs, in ms:

| What moves | p50 | p99 of each run | The slowest frame |
| --- | --- | --- | --- |
| The cursor | 0.12 | 0.29, 0.16, 0.18, 0.17, 0.16 | 0.83 |
| The list | 0.17 | 0.47, 0.48, 0.32, 0.34, 0.26 | 2.07 |

- **The worst run is at 0.48 ms, less than half of the limit.** Of the 49,507 frames, 3 took over 1 ms.
- Two runs of the cursor were taken again, as other programs used over three cores. Their p99 was 0.46 ms.
- **It is not in `evidence/` yet.** That file is about the exact code with which the phase closes, and the tuning
  of phase 12 comes before. Then it is measured again.

## First runs of G5.1

Taken on 2026-12-19 with `zig build measure-frames` and the protocol of K14, in a Hyprland without a
screen at 60 Hz. **They are not the evidence of G5.1**, which is taken when the phase closes, on a real
screen. The p99 of each of the five runs, in ms, and how idle the computer was:

| What moves | To update the interface | The whole frame | Idle |
| --- | --- | --- | --- |
| The cursor | 0.14, 0.12, 0.11, 0.06, 0.09 | 0.65, 0.71, 0.78, 0.81, **1.04** | 84, 82, 89, 95, 94 % |
| The list | 0.26, 0.50, 0.40, 0.25, 0.27 | 0.75, **1.70**, **1.98**, 0.81, 0.69 | 95, 78, 51, 96, 95 % |
| The list, with every row in the tree | 7.17, 1.03, 1.89, 0.95, 0.97 | **12.95**, **2.53**, **2.78**, **1.38**, **1.33** | 18, 76, 72, 95, 93 % |

- What gpuzi does is far below the limit. Most of the frame is the driver, which takes the commands and
  presents them: 0.2 ms at p50. In phase 1 it took 0.1 ms with everything else, on a screen at 165 Hz.
- One run of the cursor was over the limit in a computer at rest. It was the driver: 1.00 ms.
- Other programs were compiling in some of the runs. They are here too, but they say little.
- With every row in the tree a step of scroll walks through the 3,000 and does not fit in 1 ms. That is what
  `open_rows` is for, which describes only those that are seen.
