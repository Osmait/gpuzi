# Budget of phase 4: interaction

Written on 2026-12-19, before building it. On closing the phase, the last column gets the measurements.

The load is the search tool: a text field over a list of 3,000 records, with a key every 25 ms, which is as
fast as a keyboard repeats. Apart from it, a list of 100,000 rows that scrolls, a text field with 10,000
characters, and a bar that stays open for days. Every limit belongs to `Limits`, so an app can ask for less.

| Resource | How it is worked out | Estimate | Limit | Measured |
| --- | --- | --- | --- | --- |
| What can have the focus | 4,096 in a window × 16 B, for the last frame and for each one on its way | 256 KiB | 256 KiB | 224 KiB. The limit is 512 elements, not 4,096 |
| Shortcuts | 512 × 32 B. The compiler makes the table | 16 KiB | 64 KiB | Not measured. The search tool has 34 of 24 bytes |
| Where each letter starts in its text | The glyph has 2 bytes that nobody uses yet | 0 B | 0 B | 0 B |
| Text of a field | 64 KiB for each one, reserved by the app that has it | 64 KiB | 1 MiB | 4 KiB by default, and 16 KiB at most |
| Text that arrives from the clipboard | Read in pieces of 64 KiB. What is longer is refused, not cut | 1 MiB | 1 MiB | 1 MiB, reserved whole |
| Texts copied here, until others ask for them | One for the clipboard and one for the middle button. Not in the first budget | None | 2 MiB | 2 MiB, reserved whole |
| Rows of a list that exist | Those that can be seen and a few more, whatever the length of the list | 60 rows | 256 rows | Not measured. Twice the height of the window at most |
| Our memory after `init` | Nothing is reserved. xkbcommon asks for some when the keyboard changes, which needs a written exception | 0 B | 0 B | Not measured |
| CPU, a letter in a field | Shaping one line of 60 letters and painting the window | Below 0.5 ms | 1 ms | 0.03 ms |
| CPU, a letter in the search tool | The same, going over 3,000 records, and some 20 new rows | Below 1.5 ms | 6.06 ms | 0.49 ms |
| CPU, one step of scroll in a list of 100,000 rows | S3 took 430 ns without real layout or text. One or two new rows, and the window is painted | Below 0.5 ms | 1 ms | 0.17 ms |
| Processor of the bar at rest | It wakes up when the minute or the workspace changes | Below 0.1% | 1% | Below 0.01%, with the threads of the driver |

The CPU times are the p99 of `zig build measure-typing` on 2026-12-19, from the event to the instances for the
GPU, in a window of 1280 x 1080. Other programs were working on the computer.

| What happens | p50 | p99 |
| --- | --- | --- |
| A letter in a field with 60 | 0.023 ms | 0.030 ms |
| A letter in a field with 10,000 | 2.2 ms | 2.5 ms |
| A key in the search tool | 0.20 ms | 0.49 ms |
| One row down in the search tool | 0.07 ms | 0.22 ms |
| One step of the wheel, 100,000 rows | 0.08 ms | 0.17 ms |
| A jump to rows that were never seen | 0.42 ms | 0.49 ms |

The bar ran for 185 s on a screen without a monitor, in a Hyprland of its own, while the minute changed three
times and nothing else did. Its thread used 1.5 ms of processor, and all those of the driver less than 8 ms
since they started. It is one run, and not the protocol of K14.

## What the measurements say

- **A field with 10,000 letters takes 2.5 ms for each one**, five times what this said. Nothing stands out:
  all of the text is read, shaped, measured and painted again. It is less than half of a frame, and a field
  of one line is almost never that long. An editor of documents will need to keep its lines.
- Everything else is far below its limit. A list of 100,000 rows costs what its window shows.

## What could make this wrong

- Painting the whole window again costs 0.2 ms with 3,000 rows (phase 3). In a list that only has the rows
  that are seen it should be much less, and nobody has measured it.
- A text field with a very long line shapes all of it for each letter: 10,000 characters took some 0.5 ms
  in `text_cost`. If that is too much, a line has to be cut in pieces that are kept.
- The time until the letter is on the screen depends on the compositor, and is not in this budget.
- The size of what xkbcommon and the clipboard of other programs need is not ours and is not known.
