# ADR 0038: popups are floats shown elsewhere

Status: accepted, 2026-12-20. Evidence: the checks of U3, when they pass.
Closes: nothing.

## Decision

1. **A popup is an element that floats.** `Element.floats` puts the view that it shows aside while the
   rest of the window is composed, and composes it after everything else, cut only by the window. It
   gets the clicks first, and a press outside of every view that floats tells the element that floats
   it through `on_click`, and does nothing else. The tree, the frame, the tests and the simulator know
   only this, so they stay the same with and without a compositor.
2. **On Wayland each float is shown in an `xdg_popup`.** Its box in the window is the anchor of an
   `xdg_positioner`, which may slide or flip it so that it stays on the screen, also beyond the edges of
   the window. A popup opened by a press takes a grab with the serial of that press. When the
   compositor closes it (`popup_done`), that is the same as a press outside of it.
3. **The window draws what comes before the first float, and each popup draws its own range.** The
   primitives of the floats are already the last ones of the scene, one range for each. A popup draws
   its range with its box moved to its corner: the shader gets that origin as a push constant, as it
   gets the size of the window. The popups share the device, the pipeline and the glyph atlas of the
   window. The images of a popup that closes are kept for the next one, as the budget of phase 6 says.
4. **The input of a popup is turned back into the coordinates of the window**, from the box that the
   frame gave it, not from where the compositor put it. So the hit areas of the frame are right wherever
   the popup went, and nothing else has to know about it. The keyboard going to a popup with a grab is
   not a loss of focus for the app.
5. **Without a compositor the floats stay in the window.** That is the headless window, the replay and
   the simulator, and a compositor that refuses a popup: then the float is drawn in the window, as it
   was composed.

## Why

GPUI and the toolkits of the desktop show menus in popups, because a menu near the edge of a small
window must be able to leave it. Composing a float in the window first, and moving it to a popup only
when it is shown, keeps one way to compose and to test: the popup is a place to show a range that
already exists, and the coordinates of its input are the ones that were tested.

## Consequences

- A float that the compositor moved is seen where the compositor put it, and clicked as if it were
  where the frame placed it. Both are the same box, so a click on what is seen is a click on the same
  element.
- Popups are drawn after the window in the same turn. A popup that is not ready yet shows its last image.
- Each popup needs its own swapchain, which is the slow part the first time (ADR 0034).
