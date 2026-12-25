# ADR 0129: how hard a trackpad is pressed

Status: accepted, 2026-12-24. Evidence: `W7` in the plan.

Closes: nothing.

## Decision

1. `Keys.on_push` hears a `Pushed`: `none`, `click` or `deep`, how far inside of that depth, and where in the
   element. The closest element that asks hears it, as with `on_pinch`. Who hears it start hears the rest while it
   is under the pointer, and hears one `none` at the end wherever the pointer is (#278).
2. Once somebody heard a `deep` press, letting the button go is no click.
3. It is one more kind of input, so it is recorded, and the format of the recordings goes to version 10.

## Why

- **A deep press starts as a click.** Without the second point a file that is only looked at would open too when
  the finger goes up. Programs of the system do the same.
- **The word is `push` because `press` is of the buttons.** Both come together, and are not the same.

## Consequences

- Wayland has no protocol for it, so on Linux nobody hears it. The guide says to give another way too.
- No person has tried it with a real trackpad. The test on the Mac calls the view as AppKit does.
