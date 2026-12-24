# ADR 0105: a line may be cut at its start

Status: accepted, 2026-12-24. Evidence: the texts of the system `frame` of the simulator, with the fault
`start_is_cut_as_the_end`, and a test in `src/text/lines.zig`.
Closes: nothing.

## Decision

1. **`Text.Marks.cuts_start`** puts the "…" at the start of a line that does not fit, and keeps its end. It
   works with `has_ellipsis` in a text that does not wrap.
2. **It starts with a whole letter that is not a space.** A mark never loses its letter.
3. **In a text from right to left the start is on the right,** and so is the "…".
4. **A last line that fits, with more lines after it, still ends in "…".** There it says that something follows,
   and nothing is missing at its start.

## Why

A path says the most in its last name, and it was the first thing to go. GPUI has `truncate_start`. An app could
not do it by itself without knowing how wide its letters are.

## Consequences

- What was cut cannot be clicked or selected with the mouse, as at the end. Copying takes it all the same, as
  it goes by bytes.
- There is no cut in the middle. It needs two pieces of one line, and nobody asked for it.
