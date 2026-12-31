# ADR 0058: a phase for content, before the tools

Status: accepted, 2026-12-22. Evidence: none; it is a decision of the maintainer.
Closes: nothing.

## Decision

1. **A new phase 10, content, delivers version 0.7:** rows of any height [U23], free drawing [U24] and
   photos in JPEG, WebP and GIF [U25]. The readers are our own, as with SVG (ADR 0049).
2. **The later phases move one number.** The tools are phase 11 and 0.8, and the road to 1.0 is phase
   12. Their criteria keep their words with the new codes: G10.1 became G11.1, and G11.1 to G11.3 became
   G12.1 to G12.3.
3. **It closes with a chat** that has long messages, a chart and photos, used only with the keyboard and
   only with the mouse [G10.1].

## Why

The public interface was compared with the code of GPUI 0.3.0. On Linux with Wayland these three were what
an app could not do at all. They were missed when phase 8 was planned, because the maintenance app and the editor of
notes do not need them.

They come before the tools for the reason of ADR 0042: the inspector and hot reload depend on what
elements have.

## Consequences

- ADR 0037 keeps its rule, now for phases 6 to 11: build first, and measure in phase 12.
- ADR 0036, ADR 0037 and ADR 0042 name criteria of the tools and of the road to 1.0. Those are now G11.1
  and G12.1 to G12.3.
- ADR 0021 left rows of any height for when an app needed them. That is now.
- The budget of the phase is in `docs/budgets` before it starts [F1].
