# Budget of phase 11: tools

Written on 2026-12-22, before building it. On closing the phase, the last column gets the measurements.

The load is the chat of phase 10 in its window of 720 x 640, in a debug build, which is where the tools are
used. What matters most is the first row: an app that does not ask for a tool must not know that it exists.

| Resource | How it is worked out | Estimate | Limit | Measured |
| --- | --- | --- | --- | --- |
| Tools that are not asked for, memory | Nothing is reserved | 0 B | 0 B | **About 100 B, and 32 B for each type of entity,** a little over the limit |
| Tools that are not asked for, CPU | One address is read for each element that is described, and one branch | 1 ns for each | What the noise of `measure-dashboard` hides | From 0 to 3 % more in the middle case, on a busy computer. To be measured again on an idle one |
| The inspector, memory | A small frame for its panel, and 8 B for each description: 8 x 16,384 | 128 KiB, and 2 MiB of the frame | 8 MiB, without what Zig reads of the program | 128 KiB for the places. The frame was not measured alone |
| Looking at an element, CPU | Every view is described again, as for a screen reader | 0.2 ms | 4 ms, less than a frame | 1 µs for the 21 elements of a small chat, in a safe build |
| Finding its line for the first time | Zig reads the debug information of the program: 9 ms for 12 MB | 30 ms for 35 MB | 1 s, once | 25 ms |
| Finding its line after that | A search in what was read, and 256 are remembered | 0.05 ms | 1 ms | 0.02 ms |
| The memory of each view | The nodes of a view are gone through and counted | 0.1 ms for 16,384 | 4 ms | Not timed alone. It is a walk over the window |
| Loading the code again | The library is compiled, copied and opened, and the state stays | Seconds of compiler, and 10 ms of ours | 100 ms of ours | 1 s of compiler for a line of the chat. The part of gpuzi was not timed alone |
| Going back in time, memory | The state of an entity has no pointers, so it is copied: 1 KiB for each moment of the chat | 1 MiB for 1,000 moments | What the app gives | 286 B for each moment of a small chat. 4 MiB are reserved for them, and 1 MiB for the data of what was destroyed |
| Going back in time, CPU | The closest copy, and the events after it again | 10 ms | 100 ms | Less than 1 µs in a small chat, and then a whole frame. It copies, and does nothing again (ADR 0066) |

- An experiment found that the address of who calls gives the right line in the three ways of compiling,
  also the fastest one, as long as the function that asks is not put inside of its caller. A program without
  debug information says no lines.
- Whether loading again works with an app that has memory of its own was not known when this was written, as S4
  had numbers only (ADR 0012). It does, when no library is unloaded (ADR 0065).
