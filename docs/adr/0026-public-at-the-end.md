# ADR 0026: public at the end

Status: accepted, 2026-12-19. Evidence: none; it is a decision of the maintainer.
Closes: nothing.

## Decision

1. The repository becomes public on closing phase 8, which is the road to 1.0, and not phase 4 as ADR 0019
   said. The criterion G4.3 becomes G8.3 and asks for the same.
2. The work of phase 5 starts while phase 4 waits for what only time can tell: that the bar is used every day
   (G4.2). `phase_current` stays at 4 until then, and phase 5 cannot close before phase 4.

## Why

The maintainer wants to show it when it is finished. And nothing of phase 5 depends on the bar, so stopping
for days would gain nothing.

## Consequences

- Versions 0.1 to 0.4 are finished and nobody outside can try them.
- G8.1 asks for an app by somebody else. That person needs access before the repository is public.
- If using the bar shows a mistake, it goes before the work of phase 5.
