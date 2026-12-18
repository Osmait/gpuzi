# ADR 0003: the plan is verified by the build

Status: proposed, 2026-12-18. Evidence: `zig build ci`.
Closes: nothing.

## Decision

1. Every rule and criterion of `PLAN.md` has a code, and `plan/requirements.zon` says how to verify it.
2. Checks write what passed. The verifier trusts those files, never a claim.
3. What a machine cannot judge is listed as such and needs a signature tied to the source.
4. Faults are injected into copies of the source during the build, not through hooks in the code.

## Why

A plan that nobody executes drifts away from the code. In phase 0 two measurements looked right and
were measuring nothing. That is why a check must also show that it can fail: each style rule has a
sample that breaks it, each simulated system has faults to find, and each forbidden import is tried.

## Consequences

- Changing a criterion is visible in the diff, because its lock changes too.
- A fault that no longer matches the source breaks the build and has to be updated.
- The names of future checks are decided before writing them.
