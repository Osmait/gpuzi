# Style

We follow [TigerStyle](https://github.com/tigerbeetle/tigerbeetle/blob/main/docs/TIGER_STYLE.md).
This page has only what is specific to this project. The codes refer to `PLAN.md`.

## Principles, in order

When two good ideas collide, the one higher up wins.

1. Safety, then performance, then comfort.
2. Every resource has one owner and an explicit life.
3. Everything has a known limit.
4. The core runs without a GPU and without a window.
5. Every simulated failure can be repeated.
6. Incremental rendering gives the same result as rebuilding everything.
7. An optimization needs a measurement before and another after.
8. The public interface is simple even when the inside is not.
9. A dependency justifies its cost in writing.
10. A change includes its tests and its documentation.

## Checked by a tool

`zig build tidy` enforces these. `tools/tidy_samples.zig` has an example that breaks each one.

| Rule | Name in `tidy` |
| --- | --- |
| Lines of at most 100 columns | `line_length` |
| Functions of at most 70 lines. A function that returns a type is a container: its functions count | `function_length` |
| `snake_case` functions and files; `PascalCase` for what returns a type | `function_name`, `file_name` |
| No direct recursion | `recursion` |
| An ignored error has a comment that says why | `silent_catch` |
| No `usize` fields | `usize_field` |
| `TODO(#12)`, with its issue | `todo_issue` |
| `stdx.assert`, never `std.debug.assert` | `debug_assert` |
| In `src`, `stdx.reserve` and `stdx.release`, never `alloc` and `free` | `marked_reserve` |
| In `src`, `stdx.log` and never `std.log`, so that an app can choose what it hears | `log_scope` |
| No `@setFloatMode(.optimized)` | `float_mode` |
| What the build runs says in which folder | `run_folder` |
| Deterministic layers do not touch the clock, files, threads or addresses | `ambient_nondeterminism` |
| Every file is used | `dead_file` |
| The links of a document go to files that are there | `broken_link` |
| Every directory of `src/` is a layer of the table | `unknown_layer` |
| Every function is used, or at least has a test | `unused_function` |
| No 120 equal tokens, some fifteen lines, in two places of `src`. Tests may repeat | `repeated_code` |
| Files of at most 2,000 lines. Tables that a tool writes may be longer | `file_length` |
| Each mistake of `tests/faults.zon` still fits its file, whose name no other of the layer ends with | `stale_fault` |
| Tools are written in Zig | `script_language` |
| Only the dependencies on the list, with their hash | `dependency_allowlist` |
| Decision records are numbered and complete | `decision_record` |
| CI actions are pinned to a commit and can only read | `workflow_pinned` |
| The simulator runs every night with new seeds | `nightly_seeds` |

It also compares each file with the one of `origin/main`, or of the commit before, and fails when something new
took the comment of the declaration that it was written over. `zig build comments -- COMMIT` compares with
another commit.

`tidy` works on the text of one file. It does not see indirect recursion, nor a forbidden function
reached through another name. The reviewer still looks for those.

## Checked by a person

- Two useful assertions per function on average, on both sides of every boundary. An assertion
  states a fact that could be false.
- Units and qualifiers last, most significant first: `latency_ms_max`.
- Names without abbreviations.
- A comment gives the reason, as a full sentence.
- `options: struct` when two arguments of the same type could be swapped.
- Split an `assert(a and b)` in two.

## Assert, panic or error

| Situation | What to do |
| --- | --- |
| An invariant of ours is broken | `stdx.assert`, active in every mode |
| Wrong use that the compiler can see | `@compileError` |
| Wrong use while running, such as leasing an entity twice | `@panic` with the entity and the cause |
| A handle to a destroyed entity | `null`: it is normal |
| Compositor, fonts, files, clipboard, GPU | An error |
| A budget ran out | Keep the previous frame |
| A drawing has no room at the scale of a screen | Leave it out, and say so once (ADR 0086) |

No external input may cause a panic by itself.

## Memory

Our code reserves memory in `init` and never again. `stdx.PhasedAllocator` panics if it does.
