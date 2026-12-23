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
| The app of S6, memory | 149 MB in the table, and 17 MB were lists that nobody used yet | 132 MB | 149 MB, and no step slower | 132 MB in two rounds (ADR 0072). A letter takes 0.26 ms |
| The app of S6, start | The pipeline while the first view is drawn: 45 ms and 34 ms at once | 178 ms | 213 ms, what the table has | 210 ms: the 178 are not reached. The 38 ms less were on a busy computer (ADR 0073) |
| A light in the side bar of the app of S6, CPU | The window is written once and not counted before: 29 µs less | 57 µs | 86 µs, what it took on a busy computer | 29 µs, and 44 before in the same turns (ADR 0074) |
| Telling the driver what a frame draws, CPU | Recorded once for each slot and image: 0 µs, and up to 5 µs more to send it | 5 µs | 25.7 µs with the mouse and 16.3 µs in a scroll, before | 0.2 µs and 0.1 µs, and 1.7 µs more to send it with the mouse (ADR 0076) |
| Turning into pixels what did not change, CPU | It is compared and copied, and no letter is looked for: 640 shapes at 64 B | 12 µs in a letter | 45 µs, what it took | 15 µs in a letter and 8 µs with the mouse over a row (ADR 0077) |
| Turning into pixels, memory | 137 B for each shape of the largest scene | 4.3 MiB reserved, 86 KiB used | 4.5 MiB reserved for each window | Worked out from the sizes. The app of S6 has the same memory as before: 117 MB |
| The app of S6, start, once more | The driver and the first view at once: 175 ms and 100 ms | None was made | 210 ms, what the table has | 289 ms, and 338 before in the same turns, on a busy computer (ADR 0083). 185 ms in the table, with a quiet one |
| The app of S6, memory, once more | 36 MB in pages of 2 MB, half of them empty, and 10 MB of the first description | 106 MB | 132 MB, and no step slower | 109 MB, and 132 before in the same turns, on a busy computer (ADR 0084). 121 in the table, with a quiet one, where the mouse does not move before |
| A light in the side bar of the app of S6, once more, CPU | More than half of the step was painting views that had not changed | 60 % of what it took | 100 %, and the wheel no slower | 27 lights: 6.8 million instructions, and 11.3 before in the same turns. 20 turns of the wheel: 14.0, and 14.4 before (ADR 0085) |

- The check takes the fastest of many tries, which hardly changes when the computer is busy.
