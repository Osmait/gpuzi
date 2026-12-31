# ADR 0037: build first, measure last

Status: accepted, 2026-12-20. Evidence: none; it is a decision of the maintainer.
Closes: nothing.

## Decision

1. **Everything that phases 6 to 9 deliver is built first, in the order of the plan.**
2. **What needs a person, a quiet computer or a real app waits for the end.** That is the use of the
   bar [G4.2] and the look in a second compositor [K8], the measurement of G5.1, the final table of S6,
   the daily use of the maintenance app [G7.1] and the apps of G9.1.
3. **The rules of each change stay.** A check is written before its code and watched failing, a
   simulation gets its faults, a phase gets its budget before it starts, and `zig build ci` passes before
   each commit.
4. **`phase_current` does not move** while `zig build gate` lists something, as `AGENTS.md` says. The
   phases close in order once their evidence exists.

## Why

The maintainer wants the framework complete before it is tuned and tried in an app. Measuring now would
measure code that the next phases change: popups and several windows change how a frame is presented,
and animation changes when the window sleeps.

## Consequences

- Pages of the phases are written when each one closes, at the end.
- Measurements that were taken before, in `docs/budgets` and `docs/BENCHMARKS.md`, stay as they are and
  are taken again at the end.
