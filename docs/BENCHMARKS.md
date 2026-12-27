# Benchmarks

Measured on 2026-12-22: six apps, both scenarios, three rounds, in one session of an hour and a half with
nothing else running. It closes S6 ([ADR 0071](adr/0071-how-gpuzi-compares.md)).

The newest numbers of all of them are [below](#all-of-them-again-five-days-later), from 2026-12-27.

## What is measured

[gui-bench](https://github.com/zortax/gui-bench) draws the same app with each framework. It runs the
app in [fakeland](https://github.com/zortax/fakeland), a Wayland compositor without a screen,
sends it real input and times every frame.

- **The app** is an analytics workbench: a sidebar, a top bar with a search field, cards, a chart,
  filters, a table of orders and a page of messages.
- **The list** is the same rows of orders in the virtual list of each framework, with 10,000 and with
  1,000,000 rows.
- **Rows of the app:** 3,000 orders and 3,000 messages. They are real elements, not a virtual list: 33,228
  of them.
- **A response** runs from the input to the frame handed to the compositor, without the wait for the
  next refresh. The bench calls it `input_to_commit`.
- **Scrolling and the live values** are CPU per frame.
- **Memory** is the largest PSS at rest.
- **Each number** is the median of three rounds. The order of the apps turns in each round.

The computer is a Ryzen 5 5600X with an RTX 5060 Ti, NVIDIA 620.85 and Linux 7.3, with the CPU governor
`performance`. gpuzi is the commit `829bfcd`, built with ReleaseFast as the others.

**How quiet it was:** a pass started only while other programs used less than a core, and what they used
was watched to its end. The most was a fifth of a core, so none was repeated.

**What the bench marked:** 65 of the 582 measurements have the mark of a disturbed computer, after three tries.
It is always the same reason: the compositor woke over 2 ms late in a few frames. They are nearly all in the
same three steps, for the six apps: the two changes of page, and sorting the list. The median of the marked
ones and that of the others differ by less than the rounds do, so they are kept. The waits for the screen would not be
right in them, and are not in the tables.

## Who wrote each app

| App | Written by | Built by hand |
| --- | --- | --- |
| gpuzi | the author of gpuzi | switches, checkboxes and the menu; the square that turns |
| zui | the authors of zui, in their repository | everything: **it draws on a canvas by hand, with no elements and no layout** |
| dvui | **the author of gpuzi** | the switch; the square that turns |
| gooey | **the author of gpuzi** | the switch; the square that turns; the bars of the chart |
| GPUI | the authors of gui-bench (`gpui-kit`) | nothing |
| GPUI tuned | the authors of gui-bench (`gpui-kit-tuned`) | nothing; it uses the caches of GPUI |

An app written by the author of a competitor can be unfair to the other framework, even without
meaning to be. The code of the dvui and gooey apps is in the branch `phase-0`, in
`experiments/s6_compare`, for anybody to check.

## Results

In milliseconds; lower is better. The rows cover the nine kinds of step of gui-bench, the scenarios
that phase 5 of the plan names: start, rest, the mouse over something, clicks, keys, a new page,
scrolling, a new size and values that change by themselves.

### The app, 3,000 rows

| Step | gpuzi | zui | dvui | gooey | GPUI | GPUI tuned |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Mouse over a row | 0.20 | **0.18** | 20.9 | 16.6 | 200 | 199 |
| Mouse over the menu | 0.22 | **0.15** | 20.6 | 16.4 | 201 | 6.8 |
| Sort | **1.29** | 1.99 | 20.9 | 14.5 | 202 | 201 |
| Filter | **1.12** | 3.18 | 18.3 | 13.9 | 259 | 181 |
| Chart switch | 0.25 | **0.21** | 41.0 | 16.3 | 300 | 201 |
| Export menu | 0.27 | **0.15** | 31.1 | 16.9 | 200 | 198 |
| A key | 0.31 | **0.16** | 40.2 | 11.2 | 126 | 126 |
| Search | **0.96** | 1.85 | 46.5 | 8.2 | 201 | 113 |
| To the messages | **0.64** | 2.62 | 32.8 | 14.3 | 178 | 178 |
| To the orders | **0.48** | 2.61 | 32.9 | 14.4 | 177 | 179 |
| Scroll, CPU per frame | 0.19 | **0.13** | 20.1 | 16.1 | 233 | 48.7 |
| Wheel, CPU per frame | 0.25 | **0.20** | 20.3 | 16.9 | 229 | 230 |
| Fling, CPU per frame | 0.19 | **0.13** | 20.0 | 16.1 | 208 | 155 |
| Live values, CPU per frame | 0.15 | **0.12** | 19.9 | 15.5 | 195 | 5.1 |
| New size | **1.94** | 3.20 | 31.6 | 10.2 | 312 | 316 |
| New size, on the messages | **2.91** | 4.19 | 62.5 | 5.7 | 208 | 204 |
| At rest, CPU ms per second | 0.04 | 0.04 | 14.7 | 10.9 | 142 | 142 |
| At rest, memory (MB) | 149 | **100** | 142 | 252 | 333 | 333 |
| Start, to the first full frame | 213 | **165** | 304 | 234 | 741 | 734 |

### The list, 1,000,000 rows

| Step | gpuzi | zui | dvui | gooey | GPUI | GPUI tuned |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Mouse over a row | 0.21 | **0.17** | 0.69 | 0.36 | 1.47 | 1.44 |
| Sort | **0.53** | 2.79 | 19.2 | 19.0 | 16.4 | 16.3 |
| Scroll, CPU per frame | 0.18 | **0.15** | 0.74 | 0.31 | 1.04 | 1.06 |
| Wheel, CPU per frame | 0.25 | **0.22** | 0.66 | 0.39 | 1.61 | 1.66 |
| Fling, CPU per frame | 0.18 | **0.15** | 0.73 | 0.31 | 1.11 | 1.13 |
| At rest, CPU ms per second | 0.04 | 0.04 | 0.99 | 0.39 | 1.42 | 1.40 |
| At rest, memory (MB) | **87** | 95 | 160 | 339 | 126 | 127 |
| Start, to the first full frame | 206 | **158** | 220 | 269 | 241 | 248 |

### The list, 10,000 rows

| Step | gpuzi | zui | dvui | gooey | GPUI | GPUI tuned |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Mouse over a row | 0.21 | **0.18** | 0.70 | 0.37 | 1.44 | 1.53 |
| Sort | 0.52 | **0.30** | 0.91 | 0.68 | 2.35 | 2.37 |
| Scroll, CPU per frame | 0.18 | **0.16** | 0.73 | 0.32 | 1.05 | 1.07 |
| Wheel, CPU per frame | 0.26 | **0.22** | 0.66 | 0.39 | 1.61 | 1.61 |
| Fling, CPU per frame | 0.18 | **0.15** | 0.72 | 0.32 | 1.13 | 1.15 |
| At rest, CPU ms per second | 0.04 | 0.04 | 0.83 | 0.39 | 1.47 | 1.46 |
| At rest, memory (MB) | 82 | 88 | **52** | 217 | 123 | 123 |
| Start, to the first full frame | 172 | 157 | **144** | 199 | 241 | 241 |

## Again, with a newer gpuzi

The night after, only gpuzi (`982c13d`, 0.3.0) and the same zui, in turns. A round of zui was thrown away because
other programs were building, and one more of both was made. These are the two whole rounds: others used 1.1
cores at most in any ten seconds, and mostly under half of one. After three tries, 15 measurements of both keep
the mark of a disturbed computer.

Since the first tables, the memory of the lists is not written before it is used
([ADR 0072](adr/0072-a-limit-costs-nothing-until-it-is-used.md)), the orders for the GPU and the shapes are kept
from one frame to the next, the graphics card is opened while the first view is drawn
([ADR 0083](adr/0083-the-device-opens-while-the-first-view-is-drawn.md)), the memory of a window is what it
uses ([ADR 0084](adr/0084-the-memory-of-a-window-is-what-it-uses.md)), and what did not change is taken from the
frame before ([ADR 0085](adr/0085-what-did-not-change-is-taken-from-the-frame-before.md)).

The app, 3,000 rows:

| Step | first gpuzi | gpuzi | zui |
| --- | ---: | ---: | ---: |
| Mouse over a row | 0.20 | **0.17** | 0.22 |
| Mouse over the menu | 0.22 | 0.16 | 0.18 |
| Sort | 1.29 | **1.44** | 2.26 |
| Filter | 1.12 | **1.19** | 3.58 |
| Chart switch | 0.25 | 0.24 | 0.23 |
| Export menu | 0.27 | 0.21 | **0.18** |
| A key | 0.31 | 0.33 | **0.20** |
| Search | 0.96 | **0.94** | 1.99 |
| To the messages | 0.64 | **0.57** | 2.73 |
| To the orders | 0.48 | **0.60** | 2.76 |
| Scroll, CPU per frame | 0.19 | 0.16 | **0.13** |
| Wheel, CPU per frame | 0.25 | 0.22 | 0.24 |
| Fling, CPU per frame | 0.19 | 0.16 | 0.14 |
| Live values, CPU per frame | 0.15 | 0.11 | 0.12 |
| New size | 1.94 | **2.00** | 3.24 |
| New size, on the messages | 2.91 | **3.17** | 4.06 |
| At rest, CPU ms per second | 0.04 | 0.05 | 0.04 |
| At rest, memory (MB) | 149 | 121 | **107** |
| Start, to the first full frame | 213 | 185 | **168** |

The list, 1,000,000 rows and 10,000 rows:

| Step | gpuzi, 1M | zui, 1M | gpuzi, 10k | zui, 10k |
| --- | ---: | ---: | ---: | ---: |
| Mouse over a row | 0.18 | 0.19 | 0.18 | 0.20 |
| Sort | **0.50** | 2.71 | 0.50 | **0.34** |
| Scroll, CPU per frame | 0.15 | 0.16 | 0.16 | 0.15 |
| Wheel, CPU per frame | 0.22 | 0.23 | 0.24 | 0.23 |
| Fling, CPU per frame | 0.16 | 0.15 | 0.16 | 0.16 |
| At rest, CPU ms per second | 0.05 | 0.04 | 0.05 | 0.05 |
| At rest, memory (MB) | **92** | 101 | **87** | 95 |
| Start, to the first full frame | 216 | **157** | 185 | **154** |

- **What is in bold differs by more than the rounds do.** 0.01 or 0.02 ms do not.
- **In the app zui still wins** a key by 0.13 ms, the export menu and scrolling by 0.03, the memory by 14 MB and
  the start by 17 ms. In the lists it starts 31 to 59 ms before.
- **Two sessions are not compared by their milliseconds.** Sorting looked slower than in the first tables, for zui
  too. So the gpuzi of the evening before (`e5dbb67`) was measured again in the same turns as this one, five short
  rounds each: it sorts in 1.45 ms and this one in 1.49, and their rounds overlap in nearly all the steps.
- **What did change in those turns:** the memory went from 140 to 122 MB and the start from 212 to 195 ms. A new
  size may take a little more, 2.05 ms and 1.92 before.

## All of them again, five days later

On 2026-12-27, the six apps in one session of the night, both scenarios and three rounds in turns: gpuzi `1daa353`,
zui `4f66631`, dvui `850cb8e`, gooey `f31e530`, and the two apps of GPUI as gui-bench has them (`09e4a1f`). The app of
gooey had to be changed by the author of gpuzi for its new version.

**These numbers are not to be compared with the tables above.** The CPU governor was `powersave`, which lets the
compositor wake late, and the bench says that such reports are not valid for the waits of the screen. Those are not
here either. 115 of the 522 measurements keep the mark of a disturbed computer, all for that reason. All the
apps had the same conditions, and other programs used less than a third of a core at any time, so the columns can be
compared with each other. What is in bold wins by more than 0.02.

The app, 3,000 rows:

| Step | gpuzi | zui | dvui | gooey | GPUI | GPUI tuned |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Mouse over a row | 0.18 | 0.19 | 21.5 | 17.1 | 198 | 197 |
| Mouse over the menu | 0.17 | 0.17 | 21.4 | 16.6 | 198 | 7.21 |
| Sort | **1.38** | 2.35 | 21.6 | 15.0 | 202 | 202 |
| Filter | **1.24** | 2.58 | 18.9 | 14.1 | 253 | 182 |
| Chart switch | 0.24 | 0.23 | 41.1 | 16.7 | 294 | 198 |
| Export menu | 0.21 | **0.16** | 31.3 | 16.8 | 202 | 201 |
| A key | 0.24 | **0.19** | 40.7 | 11.7 | 133 | 132 |
| Search | **1.05** | 2.07 | 46.4 | 10.8 | 201 | 115 |
| To the messages | **0.57** | 2.90 | 33.3 | 15.1 | 189 | 186 |
| To the orders | **0.58** | 2.93 | 33.3 | 15.2 | 188 | 187 |
| Scroll, CPU per frame | 0.17 | 0.15 | 19.8 | 15.4 | 233 | 49.1 |
| Wheel, CPU per frame | **0.20** | 0.23 | 20.2 | 14.8 | 239 | 239 |
| Fling, CPU per frame | 0.17 | 0.15 | 19.8 | 15.3 | 250 | 249 |
| Live values, CPU per frame | 0.12 | 0.13 | 19.7 | 15.3 | 216 | 5.40 |
| New size | **2.97** | 3.20 | 31.3 | 10.9 | 330 | 332 |
| New size, on the messages | 4.68 | **4.38** | 62.4 | 7.21 | 209 | 210 |
| At rest, CPU ms per second | 0.19 | **0.04** | 15.0 | 11.1 | 142 | 142 |
| At rest, memory (MB) | 130 | **112** | 154 | 270 | 344 | 345 |
| Start, to the first full frame | 179 | **171** | 317 | 248 | 769 | 769 |

The list, 1,000,000 rows:

| Step | gpuzi | zui | dvui | gooey | GPUI | GPUI tuned |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Mouse over a row | 0.17 | 0.19 | 0.73 | 0.40 | 1.59 | 1.58 |
| Sort | **0.40** | 3.03 | 19.4 | 19.4 | 16.6 | 16.7 |
| Scroll, CPU per frame | 0.18 | 0.17 | 0.76 | 0.34 | 1.10 | 1.10 |
| Wheel, CPU per frame | **0.22** | 0.25 | 0.69 | 0.42 | 1.74 | 1.78 |
| Fling, CPU per frame | 0.18 | 0.17 | 0.76 | 0.35 | 1.21 | 1.21 |
| At rest, CPU ms per second | 0.18 | **0.04** | 0.93 | 0.42 | 1.51 | 1.49 |
| At rest, memory (MB) | **100** | 109 | 173 | 356 | 138 | 138 |
| Start, to the first full frame | 213 | **158** | 227 | 290 | 262 | 255 |

The list, 10,000 rows:

| Step | gpuzi | zui | dvui | gooey | GPUI | GPUI tuned |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Mouse over a row | **0.17** | 0.20 | 0.73 | 0.39 | 1.56 | 1.61 |
| Sort | 0.41 | **0.33** | 1.01 | 0.68 | 2.60 | 2.53 |
| Scroll, CPU per frame | 0.18 | 0.17 | 0.76 | 0.35 | 1.13 | 1.10 |
| Wheel, CPU per frame | **0.22** | 0.25 | 0.69 | 0.42 | 1.77 | 1.74 |
| Fling, CPU per frame | 0.18 | 0.17 | 0.76 | 0.34 | 1.22 | 1.20 |
| At rest, CPU ms per second | 0.17 | **0.04** | 0.90 | 0.42 | 1.48 | 1.45 |
| At rest, memory (MB) | 96 | 102 | **66** | 232 | 134 | 134 |
| Start, to the first full frame | 179 | 158 | **151** | 206 | 262 | 255 |

- **gpuzi wins what changes many things**, as before: sorting, filtering, searching and changing page take 1.7 to 5.1
  times less than in zui, and sorting a million rows 7.6 times less.
- **zui wins gpuzi in** a key, the export menu, a new size on the messages, the memory of the app, the rest, the
  start of all three, and sorting 10,000 rows.
- **Two things of gpuzi were worse than in its own measurement of 23 December**: the rest and a new size. Later commits
  give back a part of it, as the next table says.

The same night, only gpuzi, five short rounds in turns with everything else stopped: the version of 23 December, the one
of the tables above, and the one with both changes (`701f68f`). The app, 3,000 rows:

| Step | `982c13d` | `1daa353` | `701f68f` |
| --- | ---: | ---: | ---: |
| New size | **2.15** | 2.95 | 2.39 |
| New size, on the messages | **3.45** | 4.57 | 3.88 |
| At rest, CPU ms per second | **0.05** | 0.18 | 0.12 |

- **A new size** took more because, with one more yes or no in the look of a node, the compiler read several of them
  together and waited: 26 % more cycles in the same instructions. That is corrected. The rest of the difference is in
  the next table.
- **At rest** a window that nobody can see any more was drawn once for it, and is not now. What is left is the frame
  of when it is seen again, which is there on purpose: what is on the screen then has to be of that moment.

On 27 December the rest of the new size was looked for, by counting instructions. The layout and the painting opened
whole styles where they needed one field, and worked out some things twice. Again only gpuzi, four short rounds in
turns with everything else stopped, medians in milliseconds:

| Step | `982c13d` | `701f68f` | After it |
| --- | ---: | ---: | ---: |
| New size | **2.20** | 2.37 | 2.24 |
| New size, CPU per frame | 3.70 | 3.77 | **3.44** |
| New size, on the messages | **3.49** | 4.16 | 3.66 |
| New size, on the messages, CPU per frame | 5.00 | 5.48 | **4.84** |

What is left on the messages, 0.17 ms, is not explained yet.

## An app that people use

A chat with agents, made with GPUI, whose main screen was written again with gpuzi (`e5dbb67`): the side bar, the
conversation with Markdown, tables and code, the writing field, and the answer that comes live. Both ran against
the same server with invented chats, with the same input by the same clock, five rounds in turns, on the
same computer and at rest otherwise. The numbers are medians, and the CPU is of one core.

| | gpuzi | GPUI |
| --- | ---: | ---: |
| Start | **252 ms** | 414 ms |
| Memory after opening a chat | **116 MB** | 160 MB |
| Memory with a long chat read whole | **120 MB** | 189 MB |
| Scrolling that chat, 60 frames per second | **1.6 %** | 5.8 % |
| The mouse over the side bar | **0.8 %** | 2.5 % |
| Writing | **0.9 %** | 2.5 % |
| An answer that comes live, 60 frames per second | **1.5 %** | 5.9 % |
| Another chat four times each second | **1.2 %** | 3.3 % |
| The slowest frames (p95) with the mouse over the side bar | 3.9 ms | **2.0 ms** |

- **It is not the same app.** The one with gpuzi has only that screen, and lacks menus, dialogs and attachments.
  Some of its memory and of its start is due to that.
- **The author of gpuzi wrote it,** and somebody else wrote the original.
- The row of changing chats is without the animations of the original, which the other does not have. With them
  the original takes 5.2 %. The other rows have them.
- **Its slowest frames are slower** in that step. They are also slower when a chat changes, 3.5 ms and 2.6, but
  not than those of the original without animations, 4.2. All are far under the 16.7 ms of a screen of 60 Hz.
  Each app times its own frames.

## What they say

This is about the first tables, with the six apps.

- **With thousands of elements, gpuzi and zui are alone.** What takes them 0.2 to 4 ms takes 6 to 62 ms in
  dvui and gooey, and 100 to 316 ms in most steps of GPUI.
- **gpuzi wins the steps that change many things:** sorting, filtering, searching, changing page and changing
  size take 1.4 to 5.4 times less than in zui. Sorting a million rows takes 5.3 times less than in zui, and
  some 30 times less than in GPUI.
- **zui wins the small steps, by 0.02 to 0.15 ms,** in both scenarios. It also wins sorting 10,000 rows, by
  0.22 ms. gpuzi draws the whole window again in each frame, and zui only the part that changed.
- **zui wins the start by 15 to 50 ms, and in the app it needs 49 MB less.** Its app draws the data by hand;
  gpuzi keeps a tree of 33,228 elements with their layout. In the lists, where nobody keeps that tree, gpuzi
  needs 6 to 8 MB less than zui.
- **The memory of gpuzi was too high here,** and it is already less. The 149 MB of the app were 130 two days
  before. Lists of free places were written whole at the start, and since then they are not
  ([ADR 0072](adr/0072-a-limit-costs-nothing-until-it-is-used.md)). The table keeps what was measured.
- **With a virtual list every framework is fast.** GPUI then answers in 1 to 2.4 ms, except to sort a million
  rows. The app of 3,000 rows that are all real elements is a hard case on purpose.
- **dvui draws the whole app again on each frame.** That costs it about 20 ms, also at rest. Its cache keeps a
  part of the window as a texture, but the table of 3,000 rows is some 156,000 px tall, far more than a texture
  can be. So there is no tuned edition. With 10,000 rows in a list it is the smallest and the first to start.

## Repeating it

`experiments/s6_compare` in the branch `phase-0` has the two apps, the change to the runner of
gui-bench, the versions of each project and the steps. `bench/README.md` explains the app of gpuzi.
