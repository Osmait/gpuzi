# Budget of phase 5: measurement

Written on 2026-12-19, before building it. On closing the phase, the last column gets the measurements.

The load is the one of G5.1: a list of 3,000 rows with a real label in each, and a text field over it, in a
window of 1920 x 1080. Apart from it, an hour of work in the search tool, for what is recorded.

| Resource | How it is worked out | Estimate | Limit | Measured |
| --- | --- | --- | --- | --- |
| Recording, each event | 1 B for the kind, 8 for the time and up to 30 of its own | 20 B | 64 B, and the bytes of a line | |
| Recording, an hour | The mouse moves in a third of the frames, 60 times per second: 72,000 moves and as many ends of a turn | 2 MiB | What the app gives | |
| CPU, recording one event | It copies some 20 B | Below 0.001 ms | 0.01 ms | |
| Undo of a field | What was erased and where, up to 64 steps, reserved with the field | 8 KiB | 64 KiB | 9.3 KiB by default, and 33.3 KiB for the longest field |
| Text that is being composed | What an input method shows before it is accepted. Wayland sends 4,000 B at most | 4 KiB | 4 KiB | 3.9 KiB, checked when compiling. At most 3 KiB are written at once |
| Our memory after `init` | Nothing is reserved | 0 B | 0 B | |
| CPU, the cursor moves with 3,000 rows | The field is described and painted again. In phase 4 it took 0.03 ms alone | Below 0.1 ms | 1 ms [G5.1] | |
| CPU, one step of scroll with 3,000 rows | In phase 4 it took 0.17 ms with 100,000 rows and a window half as large | Below 0.4 ms | 1 ms [G5.1] | |

The limit of G5.1 is for the p99 of five runs with the protocol of K14.
