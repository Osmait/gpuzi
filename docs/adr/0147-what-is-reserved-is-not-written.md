# ADR 0147: what is reserved is not written

Status: accepted

Closes: nothing.

## Decision

**gpuzi reserves with `stdx.reserve` and gives back with `stdx.release`.** They ask the allocator of the app for
the same, and nothing is written in it. `gpuzi.reserve` and `gpuzi.release` are there for apps too.

- In debug and in every test they are the ones of Zig, which fill what they give with a mark. That is where
  somebody who reads what nobody wrote is looked for.
- The verifier refuses `alloc`, `alignedAlloc` and `free` of an allocator in `src`, outside of tests.
- What comes from `reserve` goes back with `release`, never with `free`, which would write in all of it.

## Why

gpuzi reserves everything at the start for its limits, and most of it is never used (ADR 0072). The system only
gives a page when somebody writes in it, so what is not used costs nothing. In `safe`, the way in which an app
should be built, Zig writes a mark in all that an allocator gives and takes back. That wrote in every page.

A chat app, with a long chat open, had 585 MB of its own on Linux and 577 MB on a Mac. The same app without checks
had 145 MB on the Mac, and the one with GPUI 140. Half of it was what the app reserves for itself, with the same
cause. Now the app has 74 MB on Linux, and 71 without checks. The one with GPUI has 115.

## Consequences

- The checks of `safe` stay: indexes, numbers that do not fit and `assert`. What is lost is that somebody who
  reads too early finds 0xaa there. In `safe` they find zeros or what was there before, as in `fast`.
- An app with large limits of its own should reserve them in the same way. `docs/guide/limits.md` says how.
