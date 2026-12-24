# ADR 0122: what is left of GPUI, before and after 1.0

Status: accepted, 2026-12-24. Evidence: the names of the public API of GPUI 0.3.0 and those of `docs/api.txt`.

Closes: nothing.

## Decision

1. Five groups enter phase 12, as `W1` to `W5`: shortcuts that a person changes, windows of any kind, more kinds
   of images, springs and patterns, and details of a window. They are for Linux and for a Mac.
2. The rest waits until after 1.0, in a list of the plan without codes: Windows and X11, the screen of others,
   P3, video from the GPU, views of AppKit, pressure, and the screen of a normal window.
3. The API only grows with them. If one of them cannot be done so, it says so in its own ADR.

## Why

- **The comparison of before was shorter than the truth.** ADR 0107 to 0116 came from what an app of some size
  used, and from a list by hand. This one went through every function of the platform, the window, the app and
  the elements of GPUI.
- **The five groups are what an app of any kind may need.** An editor lets people choose their keys, and a panel
  for the desktop has more than one surface.
- **The others need a dependency, another system or another format of color**, or only a few apps use them.

## Consequences

- 1.0 has five more things to wait for.
- Only names were compared. Two functions with the same name may still behave in another way.
