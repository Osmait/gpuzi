# ADR 0145: several computers share the checks

Status: accepted

Closes: nothing.

## Decision

`zig build ci` goes on being every check, on one computer. With `-Dshard=none` it leaves the faults out, and
with `-Dshard=2/6` it tries only the second of six parts of them. `zig build faults` takes the same option.

- A fault is in the part that its place in `tests/faults.zon` says, so each one is in exactly one.
- What a computer leaves to others is not in a ledger, because no ledger may name what did not run. It goes to
  the verifier apart, which says how many checks another computer has to run.
- On GitHub seven jobs do it: one for all the rest, and six for the faults. The seven have to pass.

## Why

There are 351 faults, and each one compiles a program of its own. With them, `zig build ci` takes about half an
hour with twelve processors and some 20 GB of disk. The computers that GitHub gives to a public repository have
four processors and less room than that, so a pull request of somebody else would never have been checked.

Trying fewer faults on GitHub was the other way. Then a change could pass there and fail before `main`, and only
the maintainer would see it.

## Consequences

The seven parts were run one after the other on one computer with twelve processors, which was also doing other
things. All of them passed, and each fault ran once. The part without faults took 24 minutes and 5 GB of disk,
and each sixth of the faults from two to four minutes and 1.5 GB more.

The time on GitHub has not been seen yet: the checks of a private repository are not free, and this one was
still private. If the faults take too long there, there can be more parts by changing only the workflow.
