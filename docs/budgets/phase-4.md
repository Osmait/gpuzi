# Budget of phase 4: interaction

Written on 2026-12-19, before building it. On closing the phase, the last column gets the measurements.

The load is the search tool: a text field over a list of 3,000 records, with a key every 25 ms, which is as
fast as a keyboard repeats. Apart from it, a list of 100,000 rows that scrolls, a text field with 10,000
characters, and a bar that stays open for days. Every limit belongs to `Limits`, so an app can ask for less.

| Resource | How it is worked out | Estimate | Limit | Measured |
| --- | --- | --- | --- | --- |
| What can have the focus | 4,096 in a window × 16 B, for the last frame and for each one on its way | 256 KiB | 256 KiB | |
| Shortcuts | 512 × 32 B. The compiler makes the table | 16 KiB | 64 KiB | |
| Where each letter starts in its text | The glyph has 2 bytes that nobody uses yet | 0 B | 0 B | |
| Text of a field | 64 KiB for each one, reserved by the app that has it | 64 KiB | 1 MiB | |
| Text that arrives from the clipboard | Read in pieces of 64 KiB. What is longer is refused, not cut | 1 MiB | 1 MiB | |
| Texts copied here, until others ask for them | One for the clipboard and one for the middle button. Not in the first budget | None | 2 MiB | |
| Rows of a list that exist | Those that can be seen and a few more, whatever the length of the list | 60 rows | 256 rows | |
| Our memory after `init` | Nothing is reserved. xkbcommon asks for some when the keyboard changes, which needs a written exception | 0 B | 0 B | |
| CPU, a letter in a field | Shaping one line of 60 letters and painting the window | Below 0.5 ms | 1 ms | |
| CPU, a letter in the search tool | The same, going over 3,000 records, and some 20 new rows | Below 1.5 ms | 6.06 ms | |
| CPU, one step of scroll in a list of 100,000 rows | S3 took 430 ns without real layout or text. One or two new rows, and the window is painted | Below 0.5 ms | 1 ms | |
| Processor of the bar at rest | It wakes up when the minute or the workspace changes | Below 0.1% | 1% | |

## What could make this wrong

- Painting the whole window again costs 0.2 ms with 3,000 rows (phase 3). In a list that only has the rows
  that are seen it should be much less, and nobody has measured it.
- A text field with a very long line shapes all of it for each letter: 10,000 characters took some 0.5 ms
  in `text_cost`. If that is too much, a line has to be cut in pieces that are kept.
- The time until the letter is on the screen depends on the compositor, and is not in this budget.
- The size of what xkbcommon and the clipboard of other programs need is not ours and is not known.
