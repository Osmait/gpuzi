# Budget of phase 12: what has to be put right first

Written on 2026-12-22, when the first two rows were being built and before the others. It covers what phase 10
left (ADR 0062), and then the tuning in the order of ADR 0071. Measured on the computer of the
maintainer, with `zig build measure-long` for the first two.

| Resource | How it is worked out | Estimate | Limit | Measured |
| --- | --- | --- | --- | --- |
| A letter in a text of 2,000 lines, CPU | Two sections of 256 B are shaped, and the rest is compared and passed over | 0.3 ms | 1 ms | 0.35 ms, at the start, in the middle and at the end |
| An arrow in that text, CPU | Nothing is shaped | 0.2 ms | 1 ms | 0.23 ms |
| A line of 4,096 points for the first time, CPU | Three points in each pixel, joined | 0.2 ms | 0.5 ms | 0.16 ms |
| A photo with round corners, memory | Four more pieces at most in each side of the atlas, and no pixels more | 0 B | 0 B | Not measured apart |
| A photo with a profile, time | Three tables and nine products for each pixel, 2 ns: 1600 x 1200 | 4 ms | 20 ms, when it is loaded | 4.1 ms, and 0.03 ms to read the profile |
| A photo with a profile, memory | It uses the room where the file is read | 0 B | 0 B | 0 B. The room for a PNG is 96 KiB or more |
| The app of S6, memory | 149 MB in the table, and 17 MB were lists that nobody used yet | 132 MB | 149 MB, and no step slower | 126 MB in one round (ADR 0072). A letter took 0.38 ms and not 0.31, so it is measured again |
| The app of S6, start | The pipeline while the first view is drawn: 45 ms and 34 ms at once | 178 ms | 213 ms, what the table has | Not official yet: 38 ms less in the best start, on a busy computer (ADR 0073) |
| A light in the side bar of the app of S6, CPU | The window is written once and not counted before: 29 µs less | 57 µs | 86 µs, what it took on a busy computer | 29 µs, and 44 before in the same turns (ADR 0074) |
| Telling the driver what a frame draws, CPU | Recorded once for each slot and image: 0 µs, and up to 5 µs more to send it | 5 µs | 25.7 µs with the mouse and 16.3 µs in a scroll, before | 0.2 µs and 0.1 µs, and 1.7 µs more to send it with the mouse (ADR 0076) |
| Turning into pixels what did not change, CPU | It is compared and copied, and no letter is looked for: 640 shapes at 64 B | 12 µs in a letter | 45 µs, what it took | 15 µs in a letter and 8 µs with the mouse over a row (ADR 0077) |
| Turning into pixels, memory | 137 B for each shape of the largest scene | 4.3 MiB reserved, 86 KiB used | 4.5 MiB reserved for each window | Worked out from the sizes. The app of S6 has the same memory as before: 117 MB |

- The check takes the fastest of many tries, which hardly changes when the computer is busy.
