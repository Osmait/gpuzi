# ADR 0042: every feature before the tools

Status: accepted, 2026-12-21. Evidence: none; it is a decision of the maintainer.
Closes: nothing.

## Decision

1. **A new phase 8, features, delivers version 0.5:** the other mouse buttons [U10], menus and tooltips
   [U11], text of several styles [U12], scroll on both axes [U13], control of the window [U14], fills
   [U15], grid [U16] and SVG [U17].
2. **A new phase 9, integration, delivers 0.6:** AT-SPI [U18], portals [U19], drag and drop between apps
   [U8], notifications [U20], pictures in the clipboard [U21] and touch [U22]. AT-SPI, the portals and
   U8 were in the road to 1.0.
3. **The later phases move two numbers.** The tools are phase 10 and 0.7, and the road to 1.0 is phase
   11. Their criteria keep their words with the new codes: G8.1 became G10.1, and G9.1 to G9.3 became
   G11.1 to G11.3.
4. **Phase 8 closes with an editor of notes,** which needs all that the phase adds, used only with the
   keyboard and only with the mouse [G8.1]. Phase 9 closes when Orca reads the gallery and a file goes
   from a file manager to an app and back [G9.1].

## Why

The maintenance app runs on gpuzi, but it asks for little: one style in each text, no menu, and the left button. A
look at the public interface showed what other apps would miss, and that was not in any phase.

The inspector shows what elements have, hot reload depends on how they are described, and time travel on
what their state is. Built now, they would change with each feature.

## Consequences

- ADR 0037 keeps its rule, now for phases 6 to 10: build first, and measure in phase 11.
- ADR 0036 and ADR 0037 name G8.1, G9.1 and G9.3. Those are now G10.1, G11.1 and G11.3.
- Other systems, X11 and a large widget library are still out until 1.0.
- SVG was left out by ADR 0036 because icon themes also carry PNG. Some, such as Breeze, do not. U17 opens
  that question again, and a new library would need its own ADR.
- Each of the two phases needs its budget in `docs/budgets` before it starts [F1].
