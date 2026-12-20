# Benchmarks

**Provisional.** The numbers below come from passes on different days, and the list scenario is
still missing. The final table measures all six apps, in both scenarios, in one session, with nothing else
running, and replaces this one. It is what closes S6.

## What is measured

[gui-bench](https://github.com/zortax/gui-bench) draws the same app with each framework. It runs the
app in [fakeland](https://github.com/zortax/fakeland), a Wayland compositor without a screen,
sends it real input and times every frame.

- **The app** is an analytics workbench: a sidebar, a top bar with a search field, cards, a chart,
  filters, a table of orders and a page of messages.
- **Rows:** 3,000 orders and 3,000 messages. They are real elements, not a virtual list: 33,228
  of them.
- **A response** runs from the input to the frame handed to the compositor, without the wait for the
  next refresh. The bench calls it `input_to_commit`.
- **Scrolling and the live values** are CPU per frame.
- **Memory** is the largest PSS at rest.
- **Each number** is the median of three rounds. The order of the apps turns in each round.

The computer is a Ryzen 5 5600X with an RTX 5060 Ti, NVIDIA 620.85 and Linux 7.3. Its CPU governor
was `powersave`, and the bench warns that then the compositor wakes late and its reports are not
valid. The final table is taken with `performance`.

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

| Step | gpuzi | zui | dvui | gooey | GPUI | GPUI tuned |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Mouse over a row | 0.23 | 0.22 | 22.5 | 19.2 | 227 | 215 |
| Mouse over the menu | 0.24 | 0.19 | 23.0 | 18.2 | 224 | 9.0 |
| Sort | **1.41** | 2.33 | 23.4 | 21.2 | 224 | 241 |
| Filter | **1.17** | 3.60 | 20.4 | 17.2 | 298 | 201 |
| Chart switch | 0.30 | 0.26 | 43.6 | 22.1 | 340 | 219 |
| Export menu | 0.30 | 0.21 | 33.6 | 19.4 | 216 | 225 |
| A key | 0.33 | 0.22 | 44.7 | 17.0 | 40.2 | 138 |
| Search | **0.94** | 2.10 | 47.7 | 13.7 | 211 | 122 |
| To the messages | **1.27** | 2.96 | 35.4 | 20.5 | 283 | 208 |
| To the orders | **0.61** | 2.92 | 35.0 | 17.9 | 260 | 207 |
| Scroll, CPU per frame | 0.17 | 0.14 | 20.8 | 18.9 | 233 | 113 |
| Wheel, CPU per frame | 0.23 | 0.22 | 22.1 | 20.7 | 230 | 239 |
| Fling, CPU per frame | 0.18 | 0.14 | 20.8 | 19.2 | 249 | 249 |
| Live values, CPU per frame | 0.14 | 0.12 | 20.5 | 18.0 | 243 | 7.1 |
| New size | **1.92** | 3.55 | 32.1 | 11.6 | 344 | 352 |
| New size, on the messages | **3.74** | 4.32 | 66.3 | 6.18 | 236 | 225 |
| At rest, CPU ms per second | 0.04 | 0.04 | 16.1 | 12.3 | 151 | 161 |
| At rest, memory (MB) | 130 | **98** | 157 | 251 | 395 | 396 |
| Start, to the first full frame | 221 | **205** | 331 | 260 | 1,303 | 1,301 |

**Where the numbers come from:**
- **gpuzi and zui:** the same session of 2026-12-20, at the commit `4396354` of gpuzi.
- **dvui:** a session of 2026-12-20 with an older gpuzi.
- **GPUI:** a session of 2026-12-19.
- **gooey:** one short pass of 2026-12-20, not three rounds.

## What they say

- **gpuzi wins every step that changes many things:** sorting, filtering, searching, changing page
  and changing size. Those take 1.5 to 5 times less than in zui.
- **zui is ahead in the small steps, by 10 to 90 µs.** A frame of gpuzi spends that in waking up,
  building the frame and finding each letter. zui also draws again only the part of the window that
  changed. That would be the next step for gpuzi, and it is not planned yet.
- **zui needs about 30 MB less.** The app of zui keeps the data and draws it; gpuzi keeps a tree of
  33,228 elements with their layout. The bench asks for those elements, but an app drawn by hand
  does not need them.
- **dvui draws the whole app again on each frame.** That costs it about 20 ms, also at rest. Its cache
  keeps a part of the window as a texture, but the table of 3,000 rows is some 156,000 px tall, far
  more than a texture can be, and the table is where the time goes. So there is no tuned edition.
- **GPUI takes over 200 ms in most steps** with 3,000 rows, in both editions.

## Missing for the final table

1. All six apps in one session, three rounds in turns, with nothing else running.
2. The list scenario, a virtual list of 10,000 and of 1,000,000 rows, for all six. gpuzi
   now takes up to 1,000,000 rows there; before, it stopped at 100,000.

## Repeating it

`experiments/s6_compare` in the branch `phase-0` has the two apps, the change to the runner of
gui-bench, the versions of each project and the steps. `bench/README.md` explains the app of gpuzi.
