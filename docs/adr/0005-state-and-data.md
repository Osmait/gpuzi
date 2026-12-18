# ADR 0005: state without pointers, data beside it

Status: proposed, 2026-12-18. Evidence: `s7_state` in the `phase-0` branch.
Closes: S7, D3.

## Decision

An entity has two parts:

1. **State.** No pointers, checked at compile time with an error that names the field. The framework
   copies, saves and restores it. Short texts go here as a `Text`, which lives in a store with a budget.
2. **Data.** Memory of its own, declared next to the state and owned by the entity. It is not restored
   unless the app defines `snapshot` and `restore`.

A handle names another entity. An entity never keeps a handle to its own data.

## Why

The rule was fixed before writing the code: no extra copies, no limits that a user would notice, no
handles translated by hand in several places, and at most 25% more lines than the version with slices.

The design of the plan kept the data elsewhere and a handle in the view. It did not pass: the list needed
29% more lines, all of them to reach data that was already its own. With the data beside the state the
three cases pass: 0%, +3% and -24% of lines.

## Consequences

- An answer that arrives after its view was destroyed finds a stale handle. The app writes no
  cancellation, and forgetting it cannot write to freed memory.
- A form with texts of any length gains nothing over slices. The store with a budget is the usual choice
  because there saving and restoring cost nothing to the app.
- After restoring a state, what was computed from it has to be computed again.
- "Comfortable" was judged by counting. It has to be confirmed by people who write real apps.
