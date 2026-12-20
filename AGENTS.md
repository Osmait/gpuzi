# Working on gpuzi

For people and for coding agents alike.

## A change, step by step

1. Run `zig build gate`. It lists what the current phase still needs. Pick one item.
2. Find its code in `PLAN.md` (for example `A12`) and read that section.
3. Write the check first, under the name that `plan/requirements.zon` reserves for it, and watch it
   fail.
4. Write the code until it passes.
5. In `plan/requirements.zon`, change the requirement from `.pending` to `.automatic`.
6. If the check is a simulation, add at least one fault to `tests/faults.zon` that it must catch.
7. Run `zig build ci`. Nothing is finished while it fails.

## Rules that are easy to break

- Never weaken a check, a limit or a criterion to make something pass. A criterion changes only by
  agreement, in its own commit, with its new `.lock`.
- Never write a file in `evidence/` about something that nobody measured or saw.
- Never mark a requirement as `review` because its check is hard to write.
- Do not start a layer before its phase, and do not change `phase_current` while `zig build gate`
  lists anything.
- `experiments/` is another branch. Its code is thrown away: read it, do not copy it.
- A new dependency needs a decision record first.
- Closing a phase includes its page in `docs/phases`, which is also published for the maintainer.
- Everything in the repository is written in English.
- Commit or publish only when asked.

## Where things are

| Path | What |
| --- | --- |
| `src/<layer>/` | The framework. `plan/layers.zon` says what each layer may import |
| `src/simulator/` | Random events, shortest failing trace, replay |
| `tools/` | `tidy`, the plan verifier, the test runner, the fault injector |
| `tests/` | Faults, regressions, panics, an external project |

Useful while working: `zig build test`, `zig build test -Dmodule=runtime`,`zig build tidy`,
`zig build simulate -- run --seed 1 --seeds 1000`.
