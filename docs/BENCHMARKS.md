# Benchmarks

Measured on 2026-12-22: six apps, both scenarios, three rounds, in one session of an hour and a half with
nothing else running. It closes S6 ([ADR 0071](adr/0071-how-gpuzi-compares.md)).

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

## What they say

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
