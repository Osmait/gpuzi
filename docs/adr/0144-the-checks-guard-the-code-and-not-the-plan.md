# ADR 0144: the checks guard the code, and not the plan

Status: accepted

Closes: nothing.

## Decision

The plan has been built, so its phases are over. Nobody picks an item of it any more, writes the evidence
of a phase or raises a phase. What is left for 1.0 is a short list, `zig build release`. `docs/phases` and
`docs/budgets` stay as history.

What the plan demanded stays: each requirement keeps the names of its checks, and the build fails when one
of them does not run. What changes is what the checks are for.

- **An error leaves something behind.** `tests/bugs.zon` has each one that was fixed since 0.8.0: what was
  seen, where it came from, what would notice it now, and where else it was looked for. A commit that names
  an issue without an entry there does not pass.
- **Two speeds.** `zig build check` says the most that a minute allows, after each change. `zig build ci`
  is everything, before `main`.
- **Whole apps at random.** The simulator tries each part alone against a model. `tests/whole_app` uses the
  three largest examples, and one that has every kind of control and window, as a person would who presses
  anything at any time.
- **An app cannot stop itself with a number.** `tests/misuse` says absurd values to every part of the
  interface. Refusing a frame is right. Ending the app is not.
- **What things cost is counted.** `tests/limits.zon` has the instructions of twelve steps of a whole app
  and of changing one row of 3,000, and the memory. They do not depend on what else the computer does, as
  times do.
- **Code that is hard to change is an error.** `tidy` refuses a function that nothing uses, 120 equal
  tokens in two places, and a file of more than 2,000 lines.

## Why

Of the first 278 issues, 13 were critical and 101 important, and nearly all of them passed every check of
the day. They were of five kinds: two parts that were right alone, something that an app said, another
system, a limit that somebody reached, and times that grew with the square of the content. No phase asked
for a check against any of those kinds.

The first run of the new checks agrees. The absurd values found seven more errors. The rules about the code
found eleven functions without a use or a test, and the same code written two or three times for Linux, the
Mac and Windows.

Times were left out of the checks because a busy computer makes them wrong. A count of instructions says
nothing of the graphics card, nor of waiting for memory, so `docs/BENCHMARKS.md` is still measured by hand
before a version.

## Consequences

- Where nobody counts instructions, such as in a virtual machine, on a Mac or on another processor, the
  check compares only the memory, and says so.
- The rule about equal code does not look at tests, which are easier to read when they say everything.
- A Mac is still needed before `main`: here its code is only compiled. `.github/workflows/ci.yml` has the
  job for when the repository is public.
