# ADR 0119: a popup without anything for the pointer lets it through

Status: accepted, 2026-12-24. Evidence: `tests/faults/fake_popups.zig` and the tests of `src/core/frame.zig`.

Closes: nothing.

## Decision

1. The frame says of each float whether it takes input. On Wayland, the surface of one that does not has an
   empty input region.
2. It takes input when something in it answers the pointer or the keys, when a press outside closes it, or when
   the closest element around it that hears the pointer does so with `on_inside`.

## Why

The desktop may move a popup to under the pointer. The window hears then that the pointer left, and what is
shown only while the pointer is over a control closes. That brings the pointer back, and it opens again: a
tooltip near the end of the screen blinked without an end.

## Consequences

- This adds to point 4 of ADR 0038: over such a popup, the pointer is where it really is in the window.
- Near the end of the screen a tooltip still covers its control. It can be read, and a press goes through it.
- On a Mac nothing changes. Nobody has seen whether a tooltip blinks there.
