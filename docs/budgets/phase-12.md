# Budget of phase 12: what has to be put right first

Written on 2026-12-22, when the first two rows were being built and before the others. It covers what phase 10
left (ADR 0062). The tuning of everything else gets its own rows when it starts. Measured on the computer of the
maintainer, with `zig build measure-long` for the first two.

| Resource | How it is worked out | Estimate | Limit | Measured |
| --- | --- | --- | --- | --- |
| A letter in a text of 2,000 lines, CPU | Two sections of 256 B are shaped, and the rest is compared and passed over | 0.3 ms | 1 ms | 0.35 ms, at the start, in the middle and at the end |
| An arrow in that text, CPU | Nothing is shaped | 0.2 ms | 1 ms | 0.23 ms |
| A line of 4,096 points for the first time, CPU | Three points in each pixel, joined | 0.2 ms | 0.5 ms | 0.16 ms |
| A photo with round corners, memory | Four more pieces at most in each side of the atlas, and no pixels more | 0 B | 0 B | Not measured apart |
| A photo with a profile, time | Three tables and nine products for each pixel, 2 ns: 1600 x 1200 | 4 ms | 20 ms, when it is loaded | 4.1 ms, and 0.03 ms to read the profile |
| A photo with a profile, memory | It uses the room where the file is read | 0 B | 0 B | 0 B. The room for a PNG is 96 KiB or more |

- The check takes the fastest of many tries, which hardly changes when the computer is busy.
