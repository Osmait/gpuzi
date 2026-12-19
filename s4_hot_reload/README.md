# S4: do stored handlers survive reloading the code?

## The question

The tree keeps handlers in its nodes. When the code of a view is compiled again into a new shared
library, and the host loads it without closing, what happens to the handlers that were stored before?

## The rule, written before running anything

The plan says "the handler works after reloading a `.so`". That is too short to judge the bad cases, so a
way to store handlers passes only if all of this holds, in one process that never restarts:

1. **New body:** the stored handler runs the new code, not the old one.
2. **Functions added before it:** it never runs another function.
3. **Function removed, or its argument has another type:** nothing runs, and the host notices and goes on.
4. **The state has another layout, or the code does not compile:** the new library is refused and the old
   one keeps working.
5. **20 reloads in a row** give the right result every time, with only the last library in memory.
6. **Cost:** a handler takes at most 24 bytes, and finding its function among 64 takes at most 100 ns in
   fast mode. Above that, normal builds would need another way than builds that reload.

S4 is exploratory and does not block. If nothing passes, the answer is that hot reload has to rebuild
every node before accepting input, and the decision record says so.

The table compares six ways. The pointers are there to see how they fail, not to choose them.

| Way | What the node keeps |
| --- | --- |
| `pointer_close_open` | The address of the function. The old library is freed, then the new one is loaded |
| `pointer_open_close` | The address. The new library is loaded, then the old one is freed |
| `pointer_keep` | The address. No library is ever freed |
| `index` | The place of the function in the table of the library, in order of declaration |
| `name` | A hash of 64 bits of the name, looked up in the table of the loaded library |
| `name_checked` | The same with the type of the argument in the hash. A library whose state has another layout is refused |

Each cell runs in a child process, because some crash. The 20 reloads run in one process.

## Result

**The handler works after a reload if the node keeps a name and not an address.** Only `name_checked`
passes. The table was the same in four runs.

| Change | `pointer_close_open` | `pointer_open_close` | `pointer_keep` | `index` | `name` | `name_checked` |
| --- | --- | --- | --- | --- | --- | --- |
| New body | New code, by luck | Crash | Old code | New code | New code | New code |
| Function added before | Crash | Crash | Old code | Another function | New code | New code |
| Function removed | Another function | Crash | Old code | Another function | Dropped | Dropped |
| Argument of another type | Wrong value | Crash | Old code | Wrong value | Wrong value | Dropped |
| State with another layout | Wrong field | Crash | Old code | Wrong field | Wrong field | Refused, old code |
| Does not compile | Old code | Old code | Old code | Old code | Old code | Old code |
| Same type, another meaning | New code | Crash | Old code | New code | New code | New code |

- **An address can look right.** With `pointer_close_open` the new library lands in the place of the old
  one, with the function at the same address. So a small change works, and the next one runs whatever is now
  at that place. This is worse than a crash.
- **Never freeing is safe and useless.** Nothing breaks and nobody sees the change: the old code runs.
- **The last row cannot be detected by any of the six.** `set(7)` meant 7 and now means 7 dozens. The name
  and the type are the same. Only describing the views again puts the new argument in the node, so after a
  reload every view has to be marked before any input is handled. The code left this row out of the verdict
  before the first run, although the rule above does not mention it.
- **65 reloads in one process**, through every change and back, gave 0 wrong results and left one library in
  memory. As a control, loading all versions without freeing leaves 7.
- **The path has to be new.** Loading a path that is already loaded gives back the old library, even when
  the file is another one.
- **Cost:** 24 bytes per handler. Looking for the function among 64, in the slow part of the table, takes
  18 to 45 ns in four runs, against 1 to 2 ns through a pointer. One click runs it once, so normal builds can
  use the same way.

The computer was busy with other work during the runs. That can only make the times worse than they are.
The time of a compilation was also affected, so it is not given as a result: the slowest took from 3 to
21 s.

Not tried: static data of the library, such as text, named from a node after freeing it; threads; a library
that panics; views made by two libraries; changing the state and migrating it, which belongs to phase 7.

## Repeat it

```sh
zig build run
```

It compiles the view eight times, prints the table, and fails if the verdict changes. It needs libc, because
its loader is the one that frees libraries.
