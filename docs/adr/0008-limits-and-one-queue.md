# ADR 0008: memory at the start, and one queue for everything outside

Status: accepted, 2026-12-18. Evidence: the tests of `src/runtime` and `src/platform`.
Closes: D5, D6.

## Decision

1. An app reserves all its memory in `init`, as its `Limits` say. Afterwards the allocator panics.
2. What comes from outside enters through one `EventQueue`, each event with its time. Nobody above
   `platform` asks for the time. Tasks and chance will enter the same way when they exist.
3. The loop is written once, over a kind of window and a kind of target. The tests run it with a
   window that follows a script and a target that only records.
4. Windows need `VK_EXT_swapchain_maintenance1`.

## Why

- With the memory counted in advance, running out is an answer of `init` and not a surprise later.
- One queue means one order. A run can be repeated from its events alone.
- The first tests of the loop never let time pass without an event. They missed an app that draws
  while nothing changes. The script can now say that nothing happens.
- Without that extension nobody says when the compositor is done with an image. The experiment
  waited some frames and hoped. Resizing 1,731 times in eight seconds gives no validation message.

## Consequences

- Choosing the limits is work for the author of an app. The default fits eight times the load of
  phase 1.
- The driver still reserves memory on its own. Our rule covers only what we ask for.
- While the GPU is busy the loop wakes up every millisecond to ask. A still app sleeps.
- Drivers without the extension cannot open windows. If one that matters appears, this is reviewed.
