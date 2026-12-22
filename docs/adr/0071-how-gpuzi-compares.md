# ADR 0071: how gpuzi compares, and what is tuned because of it

Status: accepted, 2026-12-22. Evidence: `docs/BENCHMARKS.md`.
Closes: S6.

## Decision

1. **The table of `docs/BENCHMARKS.md` answers S6.** Six apps, two scenarios and three rounds in one session,
   with gui-bench at `09e4a1f` and gpuzi at `829bfcd`.
2. **What is tuned next is where gpuzi loses to zui,** in this order: the memory of the app, the start, and the
   small steps.
3. **No step in which gpuzi wins may get worse than zui to win one of those.**

## Why

- S6 asks how much CPU gooey, GPUI and zui spend on updating the interface. With 3,000 rows of real elements a
  change of one thing takes 0.2 ms in gpuzi and in zui, 11 to 17 ms in gooey, and 126 to 300 ms in GPUI.
- gpuzi wins the seven steps that change many things, and zui the rest. The goal is to be ahead in all.
- The memory comes first because it got worse, from 130 to 149 MB in two days, and nobody knows why.
- The small steps come last. They are 0.02 to 0.15 ms, in frames that have 6.9 ms.

## Consequences

- Drawing again only what changed, which is what zui does, needs its own decision before it is built.
- The apps of dvui and gooey were written by the author of gpuzi. Their numbers can be unfair, and the table
  says so.
- It is one computer, with one GPU and one driver. Nothing is said of others.
- G5.1 is another question, the slowest 1 % on a real screen, and stays open.
