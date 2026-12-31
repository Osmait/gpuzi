# ADR 0036: widgets before the desktop

Status: accepted, 2026-12-20. Evidence: none; it is a decision of the maintainer.
Closes: nothing.

## Decision

1. **A new phase 6, widgets, delivers version 0.3:** images [U1], seven controls [U2], popups [U3],
   pointer shapes [U4], animation [U5], lines and rotation [U6] and a text area [U7].
2. **The later phases move one number.** The desktop is phase 7 and 0.4, the tools are phase 8 and 0.5,
   and the road to 1.0 is phase 9. Their criteria keep their words with the new codes: G6.1 became
   G7.1, G7.1 became G8.1, and G8.1 to G8.3 became G9.1 to G9.3.
3. **Phase 6 closes when a gallery of every control is used only with the keyboard and only with the
   mouse, and looks right in the reference images [G6.1].**
4. **SVG is left out.** Icon themes also carry PNG of the usual sizes.
5. **Drag and drop between apps [U8] goes to phase 9,** with the portals.

## Why

At the end of phase 5 the core, the text, the layout and the speed were done, but an app could show no
image and had no control besides the text field. The app of gui-bench built its switches and its menu
from boxes, and its spinner from 25 circles.

Phase 7 ports a maintenance app, which draws icons of the desktop, buttons, checkboxes, switches, progress bars,
selects, menus, loaders and small charts. With the old order, that phase would have had to build all of
them before the port could start, and would have become the largest of the plan.

Seven controls are not the large widget library that `PLAN.md` leaves out until 1.0.

## Consequences

- ADR 0012 says that hot reload belongs to phase 7, and ADR 0026 names G8.1 and G8.3. Those are now
  phase 8, G9.1 and G9.3.
- PNG is decoded with `std.compress.flate`, so phase 6 adds no library. Downloading PngSuite as test
  data, and whether a turn fits in the 64 bytes of D4, are decided in their own ADRs.
- Phase 6 needs its budget in `docs/budgets` before it starts [F1].
