# Working on gpuzi

For people and for coding agents alike.

## A change, step by step

1. **Write the check first,** and watch it fail. For an error, it is the shortest thing that shows it: a
   test, a seed of the simulator or a trace.
2. Write the code until it passes. Run `zig build check` as often as you like: it takes about a minute.
3. **For an error, look for the same mistake elsewhere:** in the other systems, in the controls that look
   like this one, in the other end of the same limit. Then add its entry to `tests/bugs.zon`, with what was
   seen, its class, the checks that notice it, and where else you looked.
4. **Say in `.general` which check looks for others like it** (ADR 0146): growth, a model of a control, whole
   apps, hardly any room, absurd values, a simulation. If that check did not see the error, teach it to first. If
   there can be none, say why.
5. If the check is a simulation, a whole app or an absurd value, add a mistake to `tests/faults.zon` that it
   must notice.
6. Run `zig build ci` before `main`. Nothing is finished while it fails.
7. If the change touches `src/platform/macos`, `src/gpu/metal`, or what every system shares, run
   `zig build test` on a Mac too. From Linux, `mac-code` only says that it compiles.
8. If it touches `src/platform/windows` or what every system shares, run `zig build windows-test -Dwindows` on
   Windows, or on Linux with `-fwine` too. `ci` does not even compile that code (ADR 0141).
9. Say in the message of the commit which issues it fixes: `Fixes: #12, #13`. The verifier asks for the entry of
   each one. `(#12)` at the end of a title is the number of a pull request, and says nothing.

## Rules that are easy to break

- Never weaken a check, a limit or a criterion to make something pass. A criterion of the plan changes only
  by agreement, in its own commit, with its new `.lock`.
- `tests/limits.zon` changes in the commit that needs it, which says why it is worth it.
- Do not split a file or a function only to please `tidy`. Move out what stands alone.
- Never write a file in `evidence/` about something that nobody measured or saw.
- The branch `phase-0` has the experiments of before the framework. Their code is thrown away: read it, do not
  copy it.
- A new dependency needs a decision record first.
- A change that breaks an app goes to `docs/migrating.md`, and `docs/api.txt` shows it.
- Everything in the repository is written in English.
- Commit or publish only when asked.

## Where things are

| Path | What |
| --- | --- |
| `src/<layer>/` | The framework. `plan/layers.zon` says what each layer may import |
| `src/simulator/` | Random events for each part, shortest failing trace, replay |
| `build/` | What `build.zig` does: the modules, the examples, and every check in `harness.zig` |
| `tools/` | `tidy`, the verifier of the plan, the limits, the test runner |
| `tests/` | Whole apps, absurd values, faults, errors that were fixed, regressions, an external project |

Useful while working: `zig build test -Dmodule=runtime`, and with `-Donly="dialog:"` only those tests of it;
`zig build tidy`, `zig build limits`, `zig build simulate -- run --seed 1 --seeds 1000`,
`zig build whole-app -- --app mixed --seeds 50`, and with `--room tight` the same with hardly any room;
`zig build growth`, `zig build text_area -- --seeds 100`, `zig build controls -- --only menu --seeds 100`.
`zig build release` lists what 1.0 still needs.
